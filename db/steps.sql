-- Шаги с браслета: «Команды» на айфоне присылают число, приложение его забирает.
-- Ключ для «Команд» умеет только добавлять шаги своей хозяйке и ничего не читает.

create table if not exists public.step_keys (
  user_id  uuid primary key references auth.users(id) on delete cascade,
  key_hash text not null unique check (key_hash ~ '^[0-9a-f]{64}$'),
  tz       text not null default 'Europe/Berlin'
);

create table if not exists public.steps_in (
  user_id uuid not null references auth.users(id) on delete cascade,
  day     date not null,
  steps   integer not null check (steps between 1 and 200000),
  mt      bigint not null,
  primary key (user_id, day)
);

alter table public.step_keys enable row level security;
alter table public.steps_in  enable row level security;

drop policy if exists step_keys_own on public.step_keys;
create policy step_keys_own on public.step_keys for all to authenticated
  using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);

drop policy if exists steps_in_read on public.steps_in;
create policy steps_in_read on public.steps_in for select to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists steps_in_delete on public.steps_in;
create policy steps_in_delete on public.steps_in for delete to authenticated
  using ((select auth.uid()) = user_id);

revoke all on public.step_keys, public.steps_in from anon, authenticated;
grant select, insert, update, delete on public.step_keys to authenticated;
grant select, delete on public.steps_in to authenticated;

create or replace function public.add_steps(p_key text, p_steps text, p_ago integer default 0)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  k     public.step_keys%rowtype;
  raw   text;
  n     integer;
  d     date;
begin
  select * into k from public.step_keys
   where key_hash = encode(sha256(convert_to(trim(coalesce(p_key, '')), 'UTF8')), 'hex');
  if not found then return 'Ключ не подошёл'; end if;

  -- «6 512», «6.512», «6512,0» — телефон пишет число по-своему
  raw := regexp_replace(coalesce(p_steps, ''), '[^0-9.,]', '', 'g');
  if raw ~ '^[0-9]{1,3}([.,][0-9]{3})+$' then raw := regexp_replace(raw, '[.,]', '', 'g'); end if;
  raw := replace(raw, ',', '.');
  if raw !~ '^[0-9]{1,6}([.][0-9]+)?$' then return 'Не вижу числа шагов'; end if;
  n := round(raw::numeric)::integer;
  if n < 1 or n > 200000 then return 'Шагов пока нет'; end if;

  d := (now() at time zone k.tz)::date - least(greatest(coalesce(p_ago, 0), 0), 7);
  -- за день шагов может стать только больше
  insert into public.steps_in as s (user_id, day, steps, mt)
  values (k.user_id, d, n, floor(extract(epoch from clock_timestamp()) * 1000)::bigint)
  on conflict (user_id, day) do update set steps = excluded.steps, mt = excluded.mt
   where excluded.steps > s.steps;
  return 'Готово: ' || n || ' шагов за ' || to_char(d, 'DD.MM.YYYY');
end;
$$;

revoke all on function public.add_steps(text, text, integer) from public;
grant execute on function public.add_steps(text, text, integer) to anon, authenticated;

notify pgrst, 'reload schema';
