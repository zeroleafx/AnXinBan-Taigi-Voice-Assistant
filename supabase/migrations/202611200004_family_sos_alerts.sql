create table public.family_sos_alerts (
  link_id uuid primary key references public.family_device_links(id) on delete cascade,
  latitude double precision not null check (latitude between -90 and 90),
  longitude double precision not null check (longitude between -180 and 180),
  sent_at timestamptz not null default now()
);

alter table public.family_sos_alerts enable row level security;
revoke all on public.family_sos_alerts from public, anon, authenticated;
grant select on public.family_sos_alerts to authenticated;

create policy owner_reads_recent_sos on public.family_sos_alerts
  for select to authenticated using (
    sent_at > now() - interval '24 hours' and exists (
      select 1 from public.family_device_links l
      where l.id = link_id and l.owner_id = (select auth.uid())
    )
  );

create function public.send_family_sos(p_latitude double precision, p_longitude double precision)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  pairing uuid;
begin
  select l.id into pairing from public.family_device_links l
    where l.elder_id = auth.uid() for key share;
  if not found then return false; end if;

  insert into public.family_sos_alerts (link_id, latitude, longitude)
    values (pairing, p_latitude, p_longitude)
    on conflict (link_id) do update
    set latitude = excluded.latitude, longitude = excluded.longitude,
        sent_at = excluded.sent_at;
  return true;
end;
$$;

revoke execute on function public.send_family_sos(double precision, double precision) from public, anon;
grant execute on function public.send_family_sos(double precision, double precision) to authenticated;
