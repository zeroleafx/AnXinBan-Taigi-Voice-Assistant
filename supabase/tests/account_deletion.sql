begin;
do $$
declare
  owner_id_test uuid := gen_random_uuid();
  elder uuid := gen_random_uuid();
  sibling uuid := gen_random_uuid();
  test_session uuid := gen_random_uuid();
  pair uuid;
begin
  insert into auth.users(id,is_anonymous) values (owner_id_test,false),(elder,true),(sibling,true);
  insert into auth.sessions(id,user_id,created_at) values(test_session,owner_id_test,now());
  perform set_config('request.jwt.claims',json_build_object('sub',owner_id_test,'session_id',test_session)::text,true);
  perform set_config('request.jwt.claim.sub',owner_id_test::text,true);
  assert public.account_deletion_identity() = owner_id_test;
  update auth.sessions set created_at = now()-interval '1 hour' where id=test_session;
  assert public.account_deletion_identity() is null;
  perform set_config('request.jwt.claim.sub',elder::text,true);
  perform set_config('request.jwt.claims',json_build_object('sub',elder,'session_id',test_session)::text,true);
  assert public.account_deletion_identity() is null;
  update auth.sessions set user_id=elder where id=test_session;
  assert public.account_deletion_identity() = elder;
  insert into public.family_device_links(owner_id,elder_id) values(owner_id_test,elder) returning id into pair;
  insert into public.family_device_links(owner_id,elder_id) values(owner_id_test,sibling);
  insert into public.family_sos_alerts(link_id,latitude,longitude) values(pair,24,120);
  insert into public.pairing_attempt_windows values ('user:'||elder,now(),1);
  delete from auth.users where id=elder;
  assert not exists(select from public.family_sos_alerts where link_id=pair);
  assert not exists(select from public.pairing_attempt_windows where bucket='user:'||elder);
  assert exists(select from public.family_device_links where elder_id=sibling);
  delete from auth.users where id=owner_id_test;
  assert exists(select from auth.users where id=sibling);
  assert not exists(select from public.family_device_links where elder_id=sibling);
end;
$$;
rollback;
