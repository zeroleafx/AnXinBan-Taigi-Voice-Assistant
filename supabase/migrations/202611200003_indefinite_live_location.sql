create function public.start_elder_location(p_link uuid, p_until_stopped boolean)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  token uuid := gen_random_uuid();
begin
  perform 1 from public.family_device_links
    where id = p_link and elder_id = auth.uid() for key share;
  if not found then raise exception 'Pairing required'; end if;

  insert into public.elder_live_locations (link_id, session_id, expires_at)
    values (p_link, token, case when p_until_stopped then 'infinity'::timestamptz
                               else now() + interval '1 hour' end)
    on conflict (link_id) do update
    set session_id = excluded.session_id, expires_at = excluded.expires_at,
        latitude = null, longitude = null, recorded_at = null;
  return token;
end;
$$;

-- Keep existing clients on the one-hour default.
create or replace function public.start_elder_location(p_link uuid)
returns uuid language sql security definer set search_path = '' as $$
  select public.start_elder_location(p_link, false);
$$;

revoke execute on function public.start_elder_location(uuid, boolean) from public, anon;
grant execute on function public.start_elder_location(uuid, boolean) to authenticated;
