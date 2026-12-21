create table public.family_call_preferences (
  link_id uuid primary key references public.family_device_links(id) on delete cascade,
  enabled boolean not null default true,
  reset_id uuid
);
create table public.family_alias_requests (
  id uuid primary key default gen_random_uuid(),
  link_id uuid not null references public.family_device_links(id) on delete cascade,
  phrase text not null check (char_length(btrim(phrase)) between 1 and 40),
  created_at timestamptz not null default now(),
  unique(link_id, phrase)
);
alter table public.family_call_preferences enable row level security;
alter table public.family_alias_requests enable row level security;
revoke all on public.family_call_preferences, public.family_alias_requests from public, anon, authenticated;
grant select on public.family_call_preferences to authenticated;
grant select, delete on public.family_alias_requests to authenticated;
create policy paired_read on public.family_call_preferences for select to authenticated
 using (exists (select 1 from public.family_device_links l where l.id = link_id
 and auth.uid() in (l.owner_id,l.elder_id)));
create policy owner_read on public.family_alias_requests for select to authenticated
 using (exists (select 1 from public.family_device_links l where l.id = link_id and l.owner_id = auth.uid()));
create policy owner_close on public.family_alias_requests for delete to authenticated
 using (exists (select 1 from public.family_device_links l where l.id = link_id and l.owner_id = auth.uid()));

-- A reset changes only the token. A concurrent switch change preserves it.
create function public.set_call_learning(p_link uuid, p_enabled boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.family_device_links where id=p_link and owner_id=auth.uid())
    then raise insufficient_privilege; end if;
  if p_enabled is null then
    insert into public.family_call_preferences(link_id,reset_id) values(p_link,gen_random_uuid())
    on conflict(link_id) do update set reset_id=excluded.reset_id;
  else
    insert into public.family_call_preferences(link_id,enabled) values(p_link,p_enabled)
    on conflict(link_id) do update set enabled=excluded.enabled;
  end if;
end $$;

create function public.request_call_alias(p_link uuid, p_phrase text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.family_device_links where id=p_link and elder_id=auth.uid() for update;
  if not found then raise insufficient_privilege; end if;
  if exists (select 1 from public.family_alias_requests where link_id=p_link and phrase=btrim(p_phrase)) then return; end if;
  if (select count(*) from public.family_alias_requests where link_id=p_link) >= 30
    then raise exception 'Request queue full'; end if;
  insert into public.family_alias_requests(link_id,phrase) values(p_link,btrim(p_phrase));
end $$;
revoke execute on function public.set_call_learning(uuid,boolean), public.request_call_alias(uuid,text) from public,anon;
grant execute on function public.set_call_learning(uuid,boolean), public.request_call_alias(uuid,text) to authenticated;
