-- Only explicitly corrected and published requests produce training evidence.
-- Raw correction pairs are temporary delivery payloads, not cloud model weights.
create table public.family_phonetic_corrections (
  id bigint generated always as identity primary key,
  link_id uuid not null references public.family_device_links(id) on delete cascade,
  heard text not null check (char_length(heard) between 2 and 12),
  corrected text not null check (char_length(corrected) between 2 and 12),
  approved_at timestamptz not null default now()
);
create index on public.family_phonetic_corrections(link_id,id);
alter table public.family_phonetic_corrections enable row level security;
revoke all on public.family_phonetic_corrections from public, anon, authenticated;
grant select on public.family_phonetic_corrections to authenticated;
create policy elder_read on public.family_phonetic_corrections for select to authenticated
 using (exists (select 1 from public.family_device_links l
   where l.id=link_id and l.elder_id=auth.uid()));

create function public.publish_and_learn_aliases(p_link uuid, p_items jsonb,
  p_revision bigint, p_requests uuid[], p_corrections jsonb)
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  version bigint;
begin
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
  perform 1 from public.family_device_links
    where id=p_link and owner_id=auth.uid() for update;
  if not found then raise insufficient_privilege; end if;
  if jsonb_typeof(p_corrections) is distinct from 'object'
    or octet_length(p_corrections::text)>10000 then
    raise exception 'Invalid corrections';
  end if;
  if coalesce((select enabled from public.family_call_preferences where link_id=p_link),true)
  then
    insert into public.family_phonetic_corrections(link_id,heard,corrected)
    select p_link, r.phrase, c.value
    from public.family_alias_requests r
    join jsonb_each_text(p_corrections) c on c.key=r.id::text
    where r.link_id=p_link and r.id=any(p_requests)
      and char_length(r.phrase) between 2 and 12
      and char_length(c.value)=char_length(r.phrase)
      and r.phrase<>c.value
      and (select count(*) from generate_series(1,char_length(r.phrase)) n
        where substr(r.phrase,n,1)<>substr(c.value,n,1))=1
      and exists (select 1 from jsonb_array_elements(p_items) e
        where e->>'kind'='contact' and
          (e->>'label'=c.value or exists (
            select 1 from regexp_split_to_table(e->>'aliases','[,，]') a
            where btrim(a)=c.value)));
  end if;
  -- Same transaction: stale draft or unauthorized publish rolls back evidence.
  version := public.publish_and_resolve_aliases(p_link,p_items,p_revision,p_requests);
  delete from public.family_phonetic_corrections where link_id=p_link
    and (approved_at < now()-interval '90 days' or id in (
      select id from public.family_phonetic_corrections where link_id=p_link
      order by id desc offset 100));
  return version;
end $$;

create function public.ack_phonetic_corrections(p_link uuid, p_through bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.family_device_links
    where id=p_link and elder_id=auth.uid() for update;
  if not found then raise insufficient_privilege; end if;
  delete from public.family_phonetic_corrections where link_id=p_link and id<=p_through;
end $$;

-- Invalidate undelivered evidence on a family reset or disable.
create or replace function public.set_call_learning(p_link uuid, p_enabled boolean)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.family_device_links
    where id=p_link and owner_id=auth.uid() for update;
  if not found then raise insufficient_privilege; end if;
  if p_enabled is null then
    insert into public.family_call_preferences(link_id,reset_id) values(p_link,gen_random_uuid())
    on conflict(link_id) do update set reset_id=excluded.reset_id;
  else
    insert into public.family_call_preferences(link_id,enabled) values(p_link,p_enabled)
    on conflict(link_id) do update set enabled=excluded.enabled;
  end if;
  if p_enabled is distinct from true then
    delete from public.family_phonetic_corrections where link_id=p_link;
  end if;
end $$;
revoke execute on function public.publish_and_learn_aliases(uuid,jsonb,bigint,uuid[],jsonb),
  public.ack_phonetic_corrections(uuid,bigint) from public,anon;
grant execute on function public.publish_and_learn_aliases(uuid,jsonb,bigint,uuid[],jsonb),
  public.ack_phonetic_corrections(uuid,bigint) to authenticated;
