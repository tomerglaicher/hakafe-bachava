-- הקפה בחווה · מסד הנתונים
-- להריץ פעם אחת: Supabase > SQL Editor > New query > להדביק הכל > Run

-- 1) tables
create table if not exists public.settings (
  id text primary key,
  data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.customers (
  phone text primary key,
  name text,
  stamps int not null default 0,
  free int not null default 0,
  hist jsonb not null default '[]'::jsonb,
  last jsonb not null default '[]'::jsonb,
  fav jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.orders (
  id bigint generated always as identity primary key,
  n int not null,
  name text,
  phone text not null,
  items jsonb not null,
  total numeric not null default 0,
  status text not null default 'new' check (status in ('new','making','ready','done','cancelled')),
  created_at timestamptz not null default now(),
  ready_at timestamptz
);
create index if not exists orders_created_idx on public.orders (created_at desc);

-- 2) row level security: the public (anon) can only read the menu settings.
--    everything else for the public goes through the functions below.
--    the cart owner signs in (Authentication > Users) and can see and change everything.
alter table public.settings  enable row level security;
alter table public.customers enable row level security;
alter table public.orders    enable row level security;

drop policy if exists settings_read on public.settings;
create policy settings_read on public.settings for select to anon, authenticated using (true);
drop policy if exists settings_owner on public.settings;
create policy settings_owner on public.settings for all to authenticated using (true) with check (true);
drop policy if exists customers_owner on public.customers;
create policy customers_owner on public.customers for all to authenticated using (true) with check (true);
drop policy if exists orders_owner on public.orders;
create policy orders_owner on public.orders for all to authenticated using (true) with check (true);

-- table privileges (new Supabase projects don't grant them automatically)
grant usage on schema public to anon, authenticated;
grant select on public.settings to anon, authenticated;
grant select, insert, update, delete on public.settings, public.customers, public.orders to authenticated;

-- 3) functions the customer's phone calls
create or replace function public.norm_phone(p text) returns text
language sql immutable as $$
  select regexp_replace(regexp_replace(coalesce(p,''), '\D', '', 'g'), '^972', '0')
$$;

-- place an order; returns its id and today's queue number
create or replace function public.place_order(p_name text, p_phone text, p_items jsonb, p_total numeric, p_used_free boolean default false)
returns json language plpgsql security definer set search_path = public as $$
declare
  v_phone text := norm_phone(p_phone);
  v_name text := left(coalesce(nullif(trim(p_name), ''), 'אורח/ת'), 40);
  v_n int; v_id bigint;
  v_rec jsonb;
  v_day timestamptz := (date_trunc('day', now() at time zone 'Asia/Jerusalem')) at time zone 'Asia/Jerusalem';
begin
  if v_phone !~ '^0(5\d{8}|[2-9]\d{7})$' then raise exception 'bad phone'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 30 then
    raise exception 'bad items';
  end if;
  perform pg_advisory_xact_lock(20261211);
  select coalesce(max(n), 0) + 1 into v_n from orders where created_at >= v_day;
  insert into orders (n, name, phone, items, total)
    values (v_n, v_name, v_phone, p_items, greatest(0, coalesce(p_total, 0)))
    returning id into v_id;
  v_rec := jsonb_build_object('t', (extract(epoch from now()) * 1000)::bigint, 'items', p_items);
  insert into customers (phone, name, last) values (v_phone, v_name, jsonb_build_array(v_rec))
  on conflict (phone) do update set
    name = case when nullif(trim(coalesce(p_name, '')), '') is null then customers.name else excluded.name end,
    last = (select coalesce(jsonb_agg(x order by i), '[]'::jsonb)
              from (select x, i from jsonb_array_elements(jsonb_build_array(v_rec) || customers.last) with ordinality as a(x, i)
                    order by i limit 3) s),
    free = case when p_used_free then 0 else customers.free end;
  return json_build_object('id', v_id, 'n', v_n);
end $$;

-- the status of one's own order (needs the phone it was placed with)
create or replace function public.order_status(p_id bigint, p_phone text)
returns json language sql security definer set search_path = public as $$
  select json_build_object('id', id, 'n', n, 'name', name, 'status', status, 'items', items, 'total', total,
                           't', (extract(epoch from created_at) * 1000)::bigint,
                           'readyAt', (extract(epoch from ready_at) * 1000)::bigint)
  from orders where id = p_id and phone = norm_phone(p_phone)
$$;

-- the open queue, without names or phones, for the waiting-time estimate
create or replace function public.queue()
returns json language sql security definer set search_path = public as $$
  select coalesce(json_agg(json_build_object('n', n, 'status', status, 'items', items) order by n), '[]'::json)
  from orders where status in ('new', 'making') and created_at > now() - interval '12 hours'
$$;

-- a returning customer's history, favourites and stamps, by phone
create or replace function public.customer_get(p_phone text)
returns json language sql security definer set search_path = public as $$
  select json_build_object('name', name, 'stamps', stamps, 'free', free, 'hist', hist, 'last', last, 'fav', fav)
  from customers where phone = norm_phone(p_phone)
$$;

create or replace function public.customer_set_fav(p_phone text, p_fav jsonb)
returns void language sql security definer set search_path = public as $$
  update customers set fav = case when jsonb_typeof(p_fav) = 'array' and jsonb_array_length(p_fav) <= 6 then p_fav else fav end
  where phone = norm_phone(p_phone)
$$;

revoke all on function public.place_order(text, text, jsonb, numeric, boolean) from public;
revoke all on function public.order_status(bigint, text) from public;
revoke all on function public.queue() from public;
revoke all on function public.customer_get(text) from public;
revoke all on function public.customer_set_fav(text, jsonb) from public;
grant execute on function public.place_order(text, text, jsonb, numeric, boolean) to anon, authenticated;
grant execute on function public.order_status(bigint, text) to anon, authenticated;
grant execute on function public.queue() to anon, authenticated;
grant execute on function public.customer_get(text) to anon, authenticated;
grant execute on function public.customer_set_fav(text, jsonb) to anon, authenticated;

-- 4) live updates of new orders to the owner's screen
do $$ begin
  alter publication supabase_realtime add table public.orders;
exception when duplicate_object then null; end $$;
