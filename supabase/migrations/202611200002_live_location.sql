create table public.elder_live_locations (
  link_id uuid primary key references public.family_device_links(id) on delete cascade,
  session_id uuid not null default gen_random_uuid(),
  expires_at timestamptz not null,
  latitude double precision check (latitude between -90 and 90),
  longitude double precision check (longitude between -180 and 180),
  recorded_at timestamptz
);
alter table public.elder_live_locations enable row level security;
revoke all on public.elder_live_locations from public, anon, authenticated;
grant select (link_id, expires_at, latitude, longitude, recorded_at)
  on public.elder_live_locations to authenticated;
create policy owner_reads_active_location on public.elder_live_locations
  for select to authenticated using (
    expires_at > now() and exists (
      select 1 from public.family_device_links l
      where l.id = link_id and l.owner_id = (select auth.uid())
    )
  );

create function public.start_elder_location(p_link uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  token uuid := gen_random_uuid();
begin
  perform 1 from public.family_device_links
    where id = p_link and elder_id = auth.uid() for key share;
  if not found then raise exception 'Pairing required'; end if;

  insert into public.elder_live_locations (link_id, session_id, expires_at)
    values (p_link, token, now() + interval '1 hour')
    on conflict (link_id) do update
    set session_id = excluded.session_id, expires_at = excluded.expires_at,
        latitude = null, longitude = null, recorded_at = null;
  return token;
end;
$$;

create function public.update_elder_location(
  p_link uuid, p_session uuid, p_latitude double precision,
  p_longitude double precision, p_recorded_at timestamptz
)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if p_latitude is null or p_longitude is null or p_recorded_at is null
      or p_recorded_at > now() + interval '30 seconds' then
    raise exception 'Invalid location';
  end if;
  update public.elder_live_locations s
    set latitude = p_latitude, longitude = p_longitude, recorded_at = p_recorded_at
    where s.link_id = p_link and s.session_id = p_session and s.expires_at > now()
      and (s.recorded_at is null or s.recorded_at <= p_recorded_at)
      and exists (select 1 from public.family_device_links l
                  where l.id = p_link and l.elder_id = auth.uid());
  return found;
end;
$$;

create function public.stop_elder_location(p_link uuid, p_session uuid)
returns void language sql security definer set search_path = '' as $$
  delete from public.elder_live_locations s
    where s.link_id = p_link and s.session_id = p_session
      and exists (select 1 from public.family_device_links l
                  where l.id = p_link and l.elder_id = auth.uid());
$$;

revoke execute on function public.start_elder_location(uuid) from public, anon;
revoke execute on function public.update_elder_location(uuid, uuid, double precision, double precision, timestamptz) from public, anon;
revoke execute on function public.stop_elder_location(uuid, uuid) from public, anon;
grant execute on function public.start_elder_location(uuid) to authenticated;
grant execute on function public.update_elder_location(uuid, uuid, double precision, double precision, timestamptz) to authenticated;
grant execute on function public.stop_elder_location(uuid, uuid) to authenticated;
