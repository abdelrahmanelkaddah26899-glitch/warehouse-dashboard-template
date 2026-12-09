-- Blank Warehouse Dashboard schema: run this entire file in Supabase SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.branches (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  sort_order integer not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null,
  email text,
  role text not null check (role in ('admin','warehouse','branch')),
  branch_id uuid references public.branches(id),
  created_at timestamptz not null default now(),
  constraint branch_role_requires_branch check (role <> 'branch' or branch_id is not null)
);

create table if not exists public.receipts (
  id uuid primary key default gen_random_uuid(),
  code text not null,
  employee_name text not null,
  supplier_name text,
  photo_url text,
  invoice_id uuid,
  invoice_number text,
  created_by uuid references public.profiles(id) on delete set null,
  created_by_name text,
  created_at timestamptz not null default now()
);
create index if not exists receipts_created_at_idx on public.receipts(created_at desc);
create index if not exists receipts_code_idx on public.receipts(code);
create index if not exists receipts_invoice_id_idx on public.receipts(invoice_id);

create table if not exists public.receipt_lines (
  id uuid primary key default gen_random_uuid(),
  receipt_id uuid not null references public.receipts(id) on delete cascade,
  color text not null,
  size text not null,
  warehouse_quantity integer not null default 0 check (warehouse_quantity >= 0)
);
create index if not exists receipt_lines_receipt_id_idx on public.receipt_lines(receipt_id);

create table if not exists public.receipt_quantities (
  id uuid primary key default gen_random_uuid(),
  line_id uuid not null references public.receipt_lines(id) on delete cascade,
  branch_id uuid not null references public.branches(id),
  quantity integer not null check (quantity >= 0),
  unique(line_id, branch_id)
);
create table if not exists public.branch_distribution_plans (
  id uuid primary key default gen_random_uuid(),
  line_id uuid not null references public.receipt_lines(id) on delete cascade,
  branch_id uuid not null references public.branches(id),
  planned_quantity integer not null check (planned_quantity >= 0),
  fulfilled_quantity integer not null default 0 check (fulfilled_quantity >= 0 and fulfilled_quantity <= planned_quantity),
  created_by uuid references public.profiles(id) on delete set null,
  created_by_name text,
  updated_at timestamptz not null default now(),
  unique(line_id, branch_id)
);

create or replace function public.set_receipt_creator_name()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  if new.created_by is not null then
    select full_name into new.created_by_name from public.profiles where id=new.created_by;
  end if;
  return new;
end;
$$;
drop trigger if exists receipts_set_creator_name on public.receipts;
create trigger receipts_set_creator_name before insert on public.receipts
for each row execute function public.set_receipt_creator_name();

create or replace function public.set_distribution_creator_name()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  if new.created_by is not null then
    select full_name into new.created_by_name from public.profiles where id=new.created_by;
  end if;
  return new;
end;
$$;
drop trigger if exists plans_set_creator_name on public.branch_distribution_plans;
create trigger plans_set_creator_name before insert on public.branch_distribution_plans
for each row execute function public.set_distribution_creator_name();

-- Shared internal conversation between administrators and warehouse workers.
create or replace function public.current_user_role()
returns text language sql stable security definer set search_path=public
as $$ select role from public.profiles where id=auth.uid() $$;

create table if not exists public.staff_messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references public.profiles(id) on delete cascade,
  recipient_id uuid not null references public.profiles(id) on delete cascade,
  sender_name text not null,
  sender_role text not null check (sender_role in ('admin','warehouse')),
  recipient_name text not null,
  body text not null check (char_length(body) between 1 and 2000),
  created_at timestamptz not null default now()
);
create index if not exists staff_messages_created_at_idx on public.staff_messages(created_at desc);
create index if not exists staff_messages_conversation_idx on public.staff_messages(sender_id,recipient_id,created_at desc);

create or replace function public.set_staff_message_sender()
returns trigger language plpgsql security definer set search_path=public
as $$
declare recipient_role text;
begin
  select full_name, role into new.sender_name, new.sender_role
  from public.profiles where id=new.sender_id;
  if new.sender_role not in ('admin','warehouse') then raise exception 'staff chat is only available to administrators and warehouse workers'; end if;
  select full_name, role into new.recipient_name, recipient_role
  from public.profiles where id=new.recipient_id;
  if new.recipient_id is null or recipient_role not in ('admin','warehouse') or new.recipient_id=new.sender_id then raise exception 'choose a valid staff recipient'; end if;
  if new.sender_role='warehouse' and recipient_role<>'admin' then raise exception 'warehouse workers can message administrators only'; end if;
  return new;
end;
$$;
drop trigger if exists staff_messages_set_sender on public.staff_messages;
create trigger staff_messages_set_sender before insert on public.staff_messages
for each row execute function public.set_staff_message_sender();
create or replace function public.staff_chat_contacts()
returns table(user_id uuid,full_name text,role text)
language sql stable security definer set search_path=public
as $$
  select p.id,p.full_name,p.role from public.profiles p
  where p.id<>auth.uid() and ((public.current_user_role()='admin' and p.role in ('admin','warehouse')) or (public.current_user_role()='warehouse' and p.role='admin'))
  order by p.role,p.full_name;
$$;

create or replace function public.current_user_branch()
returns uuid language sql stable security definer set search_path=public
as $$ select branch_id from public.profiles where id=auth.uid() $$;
create or replace function public.can_read_receipt(rid uuid)
returns boolean language sql stable security definer set search_path=public
as $$ select public.current_user_role() in ('admin','warehouse') or exists (
  select 1 from public.receipt_lines l join public.receipt_quantities q on q.line_id=l.id
  where l.receipt_id=rid and q.branch_id=public.current_user_branch()
) $$;

alter table public.branches enable row level security;
alter table public.profiles enable row level security;
alter table public.receipts enable row level security;
alter table public.receipt_lines enable row level security;
alter table public.receipt_quantities enable row level security;
alter table public.branch_distribution_plans enable row level security;
alter table public.staff_messages enable row level security;

drop policy if exists "branches read authenticated" on public.branches;
create policy "branches read authenticated" on public.branches for select to authenticated using (active or public.current_user_role()='admin');
drop policy if exists "admin manages branches" on public.branches;
create policy "admin manages branches" on public.branches for all to authenticated using (public.current_user_role()='admin') with check (public.current_user_role()='admin');

drop policy if exists "profile self or admin read" on public.profiles;
create policy "profile self or admin read" on public.profiles for select to authenticated using (id=auth.uid() or public.current_user_role()='admin');
drop policy if exists "staff read messages" on public.staff_messages;
create policy "staff read messages" on public.staff_messages for select to authenticated
  using (public.current_user_role() in ('admin','warehouse') and (sender_id=auth.uid() or recipient_id=auth.uid()));
drop policy if exists "staff send messages" on public.staff_messages;
create policy "staff send messages" on public.staff_messages for insert to authenticated
  with check (sender_id=auth.uid() and recipient_id<>auth.uid() and public.current_user_role() in ('admin','warehouse'));
drop policy if exists "admin updates profiles" on public.profiles;
create policy "admin updates profiles" on public.profiles for update to authenticated using (public.current_user_role()='admin') with check (public.current_user_role()='admin');
drop policy if exists "admin updates receipt code" on public.receipts;
create policy "admin updates receipt code" on public.receipts for update to authenticated using (public.current_user_role()='admin') with check (public.current_user_role()='admin');

drop policy if exists "receipts read scoped" on public.receipts;
create policy "receipts read scoped" on public.receipts for select to authenticated using (public.can_read_receipt(id));
drop policy if exists "warehouse creates receipts" on public.receipts;
create policy "warehouse creates receipts" on public.receipts for insert to authenticated with check (public.current_user_role()='warehouse' and created_by=auth.uid());
drop policy if exists "admin deletes receipts" on public.receipts;
create policy "admin deletes receipts" on public.receipts for delete to authenticated using (public.current_user_role()='admin');

drop policy if exists "receipt lines read scoped" on public.receipt_lines;
create policy "receipt lines read scoped" on public.receipt_lines for select to authenticated using (public.can_read_receipt(receipt_id));
drop policy if exists "warehouse adds receipt lines" on public.receipt_lines;
create policy "warehouse adds receipt lines" on public.receipt_lines for insert to authenticated with check (public.current_user_role()='warehouse' and exists(select 1 from public.receipts r where r.id=receipt_id and r.created_by=auth.uid()));
drop policy if exists "admin deletes receipt lines" on public.receipt_lines;
create policy "admin deletes receipt lines" on public.receipt_lines for delete to authenticated using (public.current_user_role()='admin');

drop policy if exists "quantities read scoped" on public.receipt_quantities;
create policy "quantities read scoped" on public.receipt_quantities for select to authenticated using (public.current_user_role() in ('admin','warehouse') or branch_id=public.current_user_branch());
drop policy if exists "warehouse adds quantities" on public.receipt_quantities;
drop policy if exists "admin distributes quantities" on public.receipt_quantities;
drop policy if exists "admin updates distributions" on public.receipt_quantities;
drop policy if exists "admin deletes quantities" on public.receipt_quantities;
create policy "admin deletes quantities" on public.receipt_quantities for delete to authenticated using (public.current_user_role()='admin');
drop policy if exists "distribution plans read scoped" on public.branch_distribution_plans;
create policy "distribution plans read scoped" on public.branch_distribution_plans for select to authenticated
  using (public.current_user_role() in ('admin','warehouse') or branch_id=public.current_user_branch());
drop policy if exists "admin creates distribution plans" on public.branch_distribution_plans;
drop policy if exists "admin updates distribution plans" on public.branch_distribution_plans;
drop function if exists public.distribute_receipt_quantities(uuid,jsonb);

-- Public image bucket. Receipt images are non-sensitive product photos.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values ('receipt-photos','receipt-photos',true,5242880,array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public=true,file_size_limit=5242880,allowed_mime_types=array['image/jpeg','image/png','image/webp'];
drop policy if exists "warehouse uploads receipt photos" on storage.objects;
create policy "warehouse uploads receipt photos" on storage.objects for insert to authenticated with check (bucket_id='receipt-photos' and public.current_user_role()='warehouse');
drop policy if exists "admin deletes receipt photos" on storage.objects;
create policy "admin deletes receipt photos" on storage.objects for delete to authenticated using (bucket_id='receipt-photos' and public.current_user_role()='admin');

-- Initial branches. Existing names can be renamed later from the app.
-- Start with no branches; the administrator adds their own branches.
create or replace function public.plan_branch_distribution(p_line_id uuid,p_quantities jsonb)
returns void language plpgsql security definer set search_path=public
as $$
declare received integer; requested integer; item record; fulfilled integer;
begin
  if public.current_user_role()<>'admin' then raise exception 'admin role required'; end if;
  select warehouse_quantity into received from public.receipt_lines where id=p_line_id for update;
  if not found then raise exception 'receipt line not found'; end if;
  if exists(select 1 from jsonb_array_elements(p_quantities) x where (x->>'quantity')::integer<0) then raise exception 'quantity cannot be negative'; end if;
  select coalesce(sum((x->>'quantity')::integer),0) into requested from jsonb_array_elements(p_quantities) x;
  requested:=requested+coalesce((select sum(planned_quantity) from public.branch_distribution_plans where line_id=p_line_id and branch_id not in (select (x->>'branch_id')::uuid from jsonb_array_elements(p_quantities) x)),0);
  if requested>received then raise exception 'distribution plan exceeds received central stock'; end if;
  for item in select (x->>'branch_id')::uuid branch_id,(x->>'quantity')::integer quantity from jsonb_array_elements(p_quantities) x loop
    if not exists(select 1 from public.branches where id=item.branch_id and active) then raise exception 'branch is not active'; end if;
    fulfilled:=null;
    select fulfilled_quantity into fulfilled from public.branch_distribution_plans where line_id=p_line_id and branch_id=item.branch_id for update;
    if coalesce(fulfilled,0)>item.quantity then raise exception 'new plan cannot be less than quantity already sent'; end if;
    insert into public.branch_distribution_plans(line_id,branch_id,planned_quantity,created_by)
    values(p_line_id,item.branch_id,item.quantity,auth.uid())
    on conflict(line_id,branch_id) do update set planned_quantity=excluded.planned_quantity,updated_at=now();
    fulfilled:=null;
  end loop;
end;
$$;
grant execute on function public.plan_branch_distribution(uuid,jsonb) to authenticated;

-- Save all color/size distribution plans for one receipt atomically.
create or replace function public.plan_receipt_distribution(p_receipt_id uuid,p_plans jsonb)
returns void language plpgsql security definer set search_path=public
as $$
declare item record;
begin
  if public.current_user_role()<>'admin' then raise exception 'admin role required'; end if;
  if jsonb_typeof(p_plans)<>'array' then raise exception 'plans must be an array'; end if;
  perform id from public.receipts where id=p_receipt_id for update;
  if not found then raise exception 'receipt not found'; end if;
  if exists(select 1 from (select x->>'line_id' line_id,count(*) from jsonb_array_elements(p_plans) x group by x->>'line_id' having count(*)>1) duplicates) then
    raise exception 'duplicate receipt lines in plans';
  end if;
  for item in select (x->>'line_id')::uuid line_id,x->'quantities' quantities from jsonb_array_elements(p_plans) x loop
    if jsonb_typeof(item.quantities)<>'array' then raise exception 'line quantities must be an array'; end if;
    if not exists(select 1 from public.receipt_lines where id=item.line_id and receipt_id=p_receipt_id) then
      raise exception 'receipt line does not belong to receipt';
    end if;
    perform public.plan_branch_distribution(item.line_id,item.quantities);
  end loop;
end;
$$;
grant execute on function public.plan_receipt_distribution(uuid,jsonb) to authenticated;

create or replace function public.fulfill_branch_distribution(p_plan_id uuid,p_quantity integer)
returns void language plpgsql security definer set search_path=public
as $$
declare v_line_id uuid; v_branch_id uuid; received integer; planned integer; fulfilled integer; allocated integer;
begin
  if public.current_user_role()<>'warehouse' then raise exception 'warehouse role required'; end if;
  select p.line_id,p.branch_id into v_line_id,v_branch_id from public.branch_distribution_plans p where p.id=p_plan_id;
  if not found then raise exception 'distribution plan not found'; end if;
  select warehouse_quantity into received from public.receipt_lines where id=v_line_id for update;
  select planned_quantity,fulfilled_quantity into planned,fulfilled from public.branch_distribution_plans where id=p_plan_id for update;
  if p_quantity is null or p_quantity<=0 then raise exception 'quantity must be greater than zero'; end if;
  if fulfilled+p_quantity>planned then raise exception 'quantity exceeds the remaining branch plan'; end if;
  select coalesce(sum(q.quantity),0) into allocated from public.receipt_quantities q where q.line_id=v_line_id;
  if allocated+p_quantity>received then raise exception 'quantity exceeds central warehouse stock'; end if;
  update public.branch_distribution_plans set fulfilled_quantity=fulfilled_quantity+p_quantity,updated_at=now() where id=p_plan_id;
  insert into public.receipt_quantities(line_id,branch_id,quantity) values(v_line_id,v_branch_id,p_quantity)
  on conflict(line_id,branch_id) do update set quantity=receipt_quantities.quantity+excluded.quantity;
end;
$$;
grant execute on function public.fulfill_branch_distribution(uuid,integer) to authenticated;

-- Required for PostgREST access; RLS policies above still scope rows by user role.
grant usage on schema public to authenticated;
grant insert on public.profiles to service_role;
grant select on public.profiles,
  public.branches,
  public.receipts,
  public.receipt_lines,
  public.receipt_quantities,
  public.branch_distribution_plans,
  public.staff_messages
to authenticated;
grant insert on public.branches, public.receipts, public.receipt_lines to authenticated;
grant update (code, invoice_id, invoice_number) on public.receipts to authenticated;
grant delete on public.receipts to authenticated;
revoke insert on public.staff_messages from authenticated;
grant insert (sender_id,recipient_id,body) on public.staff_messages to authenticated;
grant execute on function public.staff_chat_contacts() to authenticated;
grant update on public.branches to authenticated;

do $$ begin
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='branches') then alter publication supabase_realtime add table public.branches; end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='receipts') then alter publication supabase_realtime add table public.receipts; end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='receipt_lines') then alter publication supabase_realtime add table public.receipt_lines; end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='receipt_quantities') then alter publication supabase_realtime add table public.receipt_quantities; end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='branch_distribution_plans') then alter publication supabase_realtime add table public.branch_distribution_plans; end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='staff_messages') then alter publication supabase_realtime add table public.staff_messages; end if;
end $$;

-- IMPORTANT: Create your first account in Supabase Authentication > Users,
-- then run the one-time statement below after replacing the email and full name:
-- insert into public.profiles(id,full_name,email,role)
-- select id,'اسم المدير','admin@example.com','admin' from auth.users where email='admin@example.com';

-- Confirm all warehouse shipments for one receipt as a single transaction.
create or replace function public.fulfill_receipt_distribution(
  p_receipt_id uuid,
  p_fulfillments jsonb
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  item record;
begin
  if public.current_user_role() <> 'warehouse' then
    raise exception 'warehouse role required';
  end if;
  if jsonb_typeof(p_fulfillments) <> 'array' then
    raise exception 'fulfillments must be an array';
  end if;
  perform id from public.receipts where id = p_receipt_id for update;
  if not found then raise exception 'receipt not found'; end if;
  if exists (
    select 1 from (
      select x->>'plan_id' as plan_id, count(*)
      from jsonb_array_elements(p_fulfillments) x
      group by x->>'plan_id' having count(*) > 1
    ) duplicates
  ) then raise exception 'duplicate distribution plans'; end if;
  for item in
    select (x->>'plan_id')::uuid as plan_id, (x->>'quantity')::integer as quantity
    from jsonb_array_elements(p_fulfillments) x
  loop
    if not exists (
      select 1 from public.branch_distribution_plans p
      join public.receipt_lines l on l.id = p.line_id
      where p.id = item.plan_id and l.receipt_id = p_receipt_id
    ) then raise exception 'distribution plan does not belong to receipt'; end if;
    perform public.fulfill_branch_distribution(item.plan_id, item.quantity);
  end loop;
end;
$$;
revoke all on function public.fulfill_receipt_distribution(uuid, jsonb) from public, anon;
grant execute on function public.fulfill_receipt_distribution(uuid, jsonb) to authenticated;

create table if not exists public.model_pricing (
  code text primary key check (length(trim(code)) > 0),
  purchase_price numeric(12,2) not null check (purchase_price >= 0),
  multiplier numeric(8,3) not null check (multiplier > 0),
  calculated_price numeric(12,2) not null check (calculated_price >= 0),
  final_price numeric(12,2) not null check (final_price >= 0),
  pricing_method text not null check (pricing_method in ('alhaj_mohamed', 'previous_method')),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  confirmed_at timestamptz not null default now()
);
alter table public.model_pricing enable row level security;
revoke all on public.model_pricing from public, anon;
grant select, insert, update on public.model_pricing to authenticated;
create policy "Admins manage model pricing"
on public.model_pricing for all to authenticated
using (public.current_user_role() = 'admin')
with check (public.current_user_role() = 'admin');


create table public.return_documents (
  id uuid primary key default gen_random_uuid(),
  return_number bigint generated by default as identity unique not null,
  created_by uuid not null references auth.users(id) on delete restrict,
  employee_name text not null check (length(trim(employee_name)) > 0),
  reason text not null default '',
  created_at timestamptz not null default now()
);

create table public.return_items (
  id uuid primary key default gen_random_uuid(),
  return_id uuid not null references public.return_documents(id) on delete cascade,
  code text not null check (length(trim(code)) > 0),
  quantity integer not null check (quantity > 0),
  unit_price numeric(12,2) not null check (unit_price >= 0),
  photo_url text,
  line_order integer not null default 0 check (line_order >= 0),
  created_at timestamptz not null default now()
);

alter table public.return_documents enable row level security;
alter table public.return_items enable row level security;

grant select, insert on public.return_documents to authenticated;
grant select, insert on public.return_items to authenticated;
grant usage, select on sequence public.return_documents_return_number_seq to authenticated;

create policy "staff read return documents"
on public.return_documents for select to authenticated
using (public.current_user_role() in ('admin', 'warehouse'));

create policy "warehouse creates return documents"
on public.return_documents for insert to authenticated
with check (
  public.current_user_role() = 'warehouse'
  and created_by = (select auth.uid())
);

create policy "staff read return items"
on public.return_items for select to authenticated
using (
  exists (
    select 1 from public.return_documents d
    where d.id = return_id
  )
);

create policy "warehouse creates return items"
on public.return_items for insert to authenticated
with check (
  public.current_user_role() = 'warehouse'
  and exists (
    select 1 from public.return_documents d
    where d.id = return_id
      and d.created_by = (select auth.uid())
  )
);


alter table public.return_items
  add column if not exists photo_urls text[] not null default array[]::text[];

create or replace function public.lookup_model_purchase_price(p_code text)
returns table(code text, purchase_price numeric)
language sql
stable
security definer
set search_path = ''
as $$
  select p.code, p.purchase_price
  from public.model_pricing p
  where p.code = btrim(p_code)
    and (select auth.uid()) is not null
    and public.current_user_role() in ('admin', 'warehouse')
  limit 1
$$;

revoke all on function public.lookup_model_purchase_price(text) from public;
grant execute on function public.lookup_model_purchase_price(text) to authenticated;

comment on function public.lookup_model_purchase_price(text)
  is 'Returns only the latest saved purchase price for one item code to signed-in admins and warehouse staff.';


alter table public.return_items add column if not exists notes text not null default '';


create policy "admins and owners delete return documents"
on public.return_documents for delete to authenticated
using (
  public.current_user_role() = 'admin'
  or (public.current_user_role() = 'warehouse' and created_by = (select auth.uid()))
);

create policy "admins and owners delete return items"
on public.return_items for delete to authenticated
using (
  public.current_user_role() = 'admin'
  or (
    public.current_user_role() = 'warehouse'
    and exists (
      select 1 from public.return_documents d
      where d.id = return_items.return_id
        and d.created_by = (select auth.uid())
    )
  )
);

create or replace function public.edit_return_document(p_return_id uuid, p_reason text, p_items jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_owner uuid;
begin
  if (select auth.uid()) is null or public.current_user_role() not in ('admin','warehouse') then
    raise exception 'not authorized';
  end if;

  select d.created_by into v_owner
  from public.return_documents d
  where d.id = p_return_id
  for update;

  if not found then
    raise exception 'return not found';
  end if;

  if public.current_user_role() <> 'admin' and v_owner <> (select auth.uid()) then
    raise exception 'not authorized';
  end if;

  if p_reason is null or length(btrim(p_reason)) = 0 or length(p_reason) > 1000 then
    raise exception 'invalid return notes';
  end if;

  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) < 1 then
    raise exception 'return must contain at least one item';
  end if;

  if exists (
    select 1
    from jsonb_to_recordset(p_items) as x(code text, quantity integer, unit_price numeric, notes text, photo_urls text[], line_order integer)
    where coalesce(btrim(x.code),'') = ''
       or x.quantity is null or x.quantity < 1
       or x.unit_price is null or x.unit_price < 0
       or length(coalesce(x.notes,'')) > 1000
  ) then
    raise exception 'invalid return item';
  end if;

  update public.return_documents set reason = btrim(p_reason) where id = p_return_id;
  delete from public.return_items where return_id = p_return_id;

  insert into public.return_items(return_id, code, quantity, unit_price, notes, photo_urls, line_order)
  select p_return_id, btrim(x.code), x.quantity, x.unit_price, coalesce(x.notes,''),
         coalesce(x.photo_urls, array[]::text[]), coalesce(x.line_order,0)
  from jsonb_to_recordset(p_items) as x(code text, quantity integer, unit_price numeric, notes text, photo_urls text[], line_order integer);
end;
$$;

revoke all on function public.edit_return_document(uuid,text,jsonb) from public;
grant execute on function public.edit_return_document(uuid,text,jsonb) to authenticated;

comment on function public.edit_return_document(uuid,text,jsonb)
  is 'Atomically edits a return document and its items for admins or the owning warehouse employee.';


grant delete on public.return_documents, public.return_items to authenticated;
