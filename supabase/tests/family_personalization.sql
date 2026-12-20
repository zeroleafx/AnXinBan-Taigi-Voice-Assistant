begin;
do $$
declare
  family uuid := gen_random_uuid();
  elder uuid := gen_random_uuid();
  stranger uuid := gen_random_uuid();
  pairing uuid;
  token uuid;
  pending uuid;
  settings jsonb := '[{"kind":"contact","label":"王小明","aliases":"阿明","value":"0912345678"}]';
begin
  insert into auth.users(id) values (family),(elder),(stranger);
  insert into public.family_device_links(owner_id, elder_id)
    values(family,elder) returning id into pairing;
  insert into public.elder_snapshots(link_id) values(pairing) on conflict do nothing;
  perform set_config('role','authenticated',true);
  perform set_config('request.jwt.claim.sub',elder::text,true);
  perform public.request_call_alias(pairing,'阿明');
  perform public.request_call_alias(pairing,'阿明');
  perform public.deliver_call_alias(pairing,repeat('a',32),'阿明','王小明','0912345678');
  assert not exists(select 1 from public.family_alias_requests);
  begin
    perform public.set_call_learning(pairing,false);
    raise exception 'elder changed family settings';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub',family::text,true);
  assert (select count(*)=1 from public.family_alias_requests where link_id=pairing);
  perform public.set_call_learning(pairing,false);
  assert exists(select 1 from public.family_alias_requests where link_id=pairing
    and contact_name='王小明' and contact_number='0912345678');
  perform public.set_call_learning(pairing,null);
  select reset_id into token from public.family_call_preferences where link_id=pairing and not enabled;
  assert token is not null;
  perform public.set_call_learning(pairing,true);
  perform set_config('request.jwt.claim.sub',elder::text,true);
  assert exists(select 1 from public.family_call_preferences where link_id=pairing and enabled and reset_id=token);
  perform set_config('request.jwt.claim.sub',stranger::text,true);
  assert not exists(select 1 from public.family_alias_requests);
  assert not exists(select 1 from public.family_call_preferences);
  begin
    perform public.request_call_alias(pairing,'test');
    raise exception 'stranger created request';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.suggest_call_alias(pairing,'阿明','其他人','0922');
    raise exception 'stranger changed contact';
  exception when insufficient_privilege then null;
  end;
  delete from public.family_alias_requests where link_id=pairing;
  perform set_config('request.jwt.claim.sub',family::text,true);
  select id into strict pending from public.family_alias_requests where link_id=pairing;
  begin
    perform public.publish_and_resolve_aliases(pairing,settings,99,array[pending]);
    raise exception 'accepted stale publish';
  exception when others then
    if sqlerrm not like 'Settings changed%' then raise; end if;
  end;
  assert exists(select 1 from public.family_alias_requests where id=pending);
  perform public.publish_and_resolve_aliases(pairing,settings,0,array[pending]);
  assert exists(select 1 from public.family_call_preferences where link_id=pairing and resolved_revision=1 and reset_id=token);
  perform set_config('request.jwt.claim.sub',elder::text,true);
  perform public.deliver_call_alias(pairing,repeat('a',32),'阿明','王小明','0912345678');
  perform public.deliver_call_alias(pairing,repeat('b',32),'阿美',null,null);
  perform set_config('request.jwt.claim.sub',family::text,true);
  assert not exists(select 1 from public.family_alias_requests where link_id=pairing and phrase='阿明');
  select id into strict pending from public.family_alias_requests where link_id=pairing;
  perform set_config('request.jwt.claim.sub',elder::text,true);
  perform public.deliver_call_alias(pairing,repeat('c',32),'阿美','王小美','0912');
  perform set_config('request.jwt.claim.sub',family::text,true);
  perform public.publish_and_resolve_aliases(pairing,settings,1,array[pending]);
  assert exists(select 1 from public.family_alias_requests where link_id=pairing and id<>pending);
  delete from public.family_alias_requests where link_id=pairing;
  assert found;
  delete from public.family_device_links where id=pairing;
  reset role;
  assert not exists(select 1 from public.family_call_preferences where link_id=pairing);
end $$;
rollback;
