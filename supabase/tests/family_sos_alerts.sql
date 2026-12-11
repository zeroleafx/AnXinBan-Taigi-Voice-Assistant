begin;
do $$
declare
  owner uuid := gen_random_uuid();
  elder uuid := gen_random_uuid();
  stranger uuid := gen_random_uuid();
  pairing uuid;
  sent_at timestamptz;
begin
  insert into auth.users(id) values (owner), (elder), (stranger);
  insert into public.family_device_links(owner_id, elder_id)
    values (owner, elder) returning id into pairing;

  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', stranger::text, true);
  assert not public.send_family_sos(25, 121);
  perform set_config('request.jwt.claim.sub', elder::text, true);
  assert public.send_family_sos(25, 121);
  assert public.send_family_sos(24, 120);
  assert not exists (select 1 from public.family_sos_alerts);

  perform set_config('request.jwt.claim.sub', stranger::text, true);
  assert not exists (select 1 from public.family_sos_alerts);

  perform set_config('request.jwt.claim.sub', owner::text, true);
  assert (select count(*) = 1 from public.family_sos_alerts);
  assert exists (select 1 from public.family_sos_alerts
    where link_id = pairing and latitude = 24 and longitude = 120);
  select alert.sent_at into sent_at
    from public.family_sos_alerts alert where alert.link_id = pairing;
  assert not public.resolve_family_sos(pairing, sent_at - interval '1 second');
  perform set_config('request.jwt.claim.sub', stranger::text, true);
  assert not public.resolve_family_sos(pairing, sent_at);
  perform set_config('request.jwt.claim.sub', owner::text, true);
  assert public.resolve_family_sos(pairing, sent_at);
  assert not exists (select 1 from public.family_sos_alerts);
  perform set_config('request.jwt.claim.sub', elder::text, true);
  assert public.send_family_sos(25, 121);
  perform set_config('request.jwt.claim.sub', owner::text, true);
  delete from public.family_device_links where id = pairing;
  reset role;
  assert not exists (select 1 from public.family_sos_alerts where link_id = pairing);
end $$;
rollback;
