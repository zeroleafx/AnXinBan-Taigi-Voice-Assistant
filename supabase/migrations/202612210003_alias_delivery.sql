-- A receipt survives removal of the inbox item. A timed-out retry must not
-- recreate an already resolved request. No contact details are retained here.
create table public.alias_delivery_receipts (
  link_id uuid references public.family_device_links(id) on delete cascade,
  delivery_id text check (delivery_id ~ '^[0-9a-f]{32}$'),
  primary key(link_id, delivery_id)
);
alter table public.alias_delivery_receipts enable row level security;
revoke all on public.alias_delivery_receipts from public, anon, authenticated;

create function public.deliver_call_alias(p_link uuid, p_delivery text,
  p_phrase text, p_name text, p_number text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.family_device_links
    where id=p_link and elder_id=auth.uid() for update;
  if not found then raise insufficient_privilege; end if;
  insert into public.alias_delivery_receipts values(p_link,p_delivery)
    on conflict do nothing;
  if not found then return; end if;
  if p_name is null and p_number is null then
    perform public.request_call_alias(p_link,p_phrase);
  else
    perform public.suggest_call_alias(p_link,p_phrase,p_name,p_number);
  end if;
end;
$$;

alter table public.family_call_preferences add column resolved_revision bigint;
create function public.publish_and_resolve_aliases(p_link uuid, p_items jsonb,
  p_revision bigint, p_requests uuid[])
returns bigint language plpgsql security definer set search_path = '' as $$
declare
  version bigint;
begin
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
  perform 1 from public.family_device_links
    where id=p_link and owner_id=auth.uid() for update;
  if not found then raise insufficient_privilege; end if;
  version := public.publish_elder_settings(p_link,p_items,p_revision);
  delete from public.family_alias_requests
    where link_id=p_link and id=any(p_requests);
  if found then
    insert into public.family_call_preferences(link_id,resolved_revision)
      values(p_link,version)
      on conflict(link_id) do update set resolved_revision=excluded.resolved_revision;
  end if;
  return version;
end;
$$;
revoke execute on function public.deliver_call_alias(uuid,text,text,text,text),
  public.publish_and_resolve_aliases(uuid,jsonb,bigint,uuid[]) from public,anon;
grant execute on function public.deliver_call_alias(uuid,text,text,text,text),
  public.publish_and_resolve_aliases(uuid,jsonb,bigint,uuid[]) to authenticated;
