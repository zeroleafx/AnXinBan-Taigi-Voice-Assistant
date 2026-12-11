create function public.resolve_family_sos(p_link uuid, p_sent_at timestamptz)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  delete from public.family_sos_alerts alert
  where alert.link_id = p_link and alert.sent_at = p_sent_at
    and exists (
      select 1 from public.family_device_links link
      where link.id = alert.link_id and link.owner_id = auth.uid()
    );
  return found;
end;
$$;

revoke execute on function public.resolve_family_sos(uuid, timestamptz) from public, anon;
grant execute on function public.resolve_family_sos(uuid, timestamptz) to authenticated;
