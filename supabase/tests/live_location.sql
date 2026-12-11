begin;
do $$
declare
  owner uuid := gen_random_uuid();
  elder uuid := gen_random_uuid();
  stranger uuid := gen_random_uuid();
  pairing uuid;
  session uuid;
  replacement uuid;
begin
  insert into auth.users(id) values (owner), (elder), (stranger);
  insert into public.family_device_links(owner_id, elder_id)
    values (owner, elder) returning id into pairing;

  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', stranger::text, true);
  begin
    perform public.start_elder_location(pairing);
    raise exception 'Unexpected access';
  exception when others then
    if sqlerrm <> 'Pairing required' then raise; end if;
  end;

  perform set_config('request.jwt.claim.sub', elder::text, true);
  session := public.start_elder_location(pairing);
  assert public.update_elder_location(pairing, session, 25, 121, now());
  assert not exists (select link_id from public.elder_live_locations);

  perform set_config('request.jwt.claim.sub', stranger::text, true);
  assert not public.update_elder_location(pairing, session, 26, 122, now());
  assert not exists (select link_id from public.elder_live_locations);

  perform set_config('request.jwt.claim.sub', owner::text, true);
  assert exists (select link_id from public.elder_live_locations
    where link_id = pairing and latitude = 25 and longitude = 121);

  perform set_config('request.jwt.claim.sub', elder::text, true);
  replacement := public.start_elder_location(pairing, true);
  assert not public.update_elder_location(pairing, session, 26, 122, now());
  assert public.update_elder_location(pairing, replacement, 25, 121, now());
  perform set_config('request.jwt.claim.sub', owner::text, true);
  assert exists (select link_id from public.elder_live_locations
    where link_id = pairing and expires_at = 'infinity'::timestamptz);
  perform set_config('request.jwt.claim.sub', elder::text, true);
  perform public.stop_elder_location(pairing, replacement);

  perform set_config('request.jwt.claim.sub', owner::text, true);
  assert not exists (select link_id from public.elder_live_locations);

  perform set_config('request.jwt.claim.sub', elder::text, true);
  session := public.start_elder_location(pairing);
  assert public.update_elder_location(pairing, session, 25, 121, now());
  perform set_config('request.jwt.claim.sub', owner::text, true);
  delete from public.family_device_links where id = pairing;
  assert not exists (select link_id from public.elder_live_locations);
  reset role;
  assert not exists (select link_id from public.elder_live_locations);
end $$;
rollback;
