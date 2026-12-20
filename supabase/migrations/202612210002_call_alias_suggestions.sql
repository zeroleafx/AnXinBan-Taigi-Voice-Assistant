alter table public.family_alias_requests
  add column contact_name text,
  add column contact_number text,
  add constraint valid_suggested_contact check (
    (contact_name is null and contact_number is null) or
    (contact_name is not null and contact_number is not null and
     char_length(btrim(contact_name)) between 1 and 120 and
     char_length(contact_number) between 1 and 50 and contact_number ~ '[0-9]')
  );

create function public.suggest_call_alias(p_link uuid, p_phrase text, p_name text, p_number text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  -- Reuse the pairing check, link lock, queue limit and phrase deduplication.
  perform public.request_call_alias(p_link, p_phrase);
  if p_name is null or p_number is null then raise exception 'Missing contact'; end if;
  -- A stale family screen must not close a newer correction by its old id.
  update public.family_alias_requests
    set contact_name=btrim(p_name), contact_number=btrim(p_number),
        id=gen_random_uuid(), created_at=now()
    where link_id=p_link and phrase=btrim(p_phrase)
      and (contact_name, contact_number) is distinct from (btrim(p_name), btrim(p_number));
end;
$$;
revoke execute on function public.suggest_call_alias(uuid,text,text,text) from public,anon;
grant execute on function public.suggest_call_alias(uuid,text,text,text) to authenticated;
