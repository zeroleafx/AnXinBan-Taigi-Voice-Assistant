begin;
do $$
declare
  family uuid := gen_random_uuid();
  elder uuid := gen_random_uuid();
  stranger uuid := gen_random_uuid();
  pairing uuid;
  pending uuid;
  settings jsonb := '[{"kind":"contact","label":"王小明","aliases":"阿明","value":"0912345678"}]';
  through_id bigint;
begin
  insert into auth.users(id) values (family),(elder),(stranger);
  insert into public.family_device_links(owner_id,elder_id)
    values(family,elder) returning id into pairing;
  insert into public.elder_snapshots(link_id) values(pairing) on conflict do nothing;
  perform set_config('role','authenticated',true);
  perform set_config('request.jwt.claim.sub',elder::text,true);
  perform public.request_call_alias(pairing,'阿民');
  perform set_config('request.jwt.claim.sub',family::text,true);
  select id into strict pending from public.family_alias_requests where link_id=pairing;
  -- Stale publication must not produce an approval.
  begin
    perform public.publish_and_learn_aliases(pairing,settings,99,array[pending],jsonb_build_object(pending::text,'阿明'));
    raise exception 'accepted stale publish';
  exception when others then
    if sqlerrm not like 'Settings changed%' then raise; end if;
  end;
  perform set_config('request.jwt.claim.sub',elder::text,true);
  assert not exists(select 1 from public.family_phonetic_corrections);
  begin
    perform public.publish_and_learn_aliases(pairing,settings,0,array[pending],jsonb_build_object(pending::text,'阿明'));
    raise exception 'elder published approval';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub',family::text,true);
  perform public.publish_and_learn_aliases(pairing,settings,0,array[pending],jsonb_build_object(pending::text,'阿明'));
  -- Lost publication response cannot duplicate the resolved request.
  perform public.publish_and_learn_aliases(pairing,settings,0,array[pending],jsonb_build_object(pending::text,'阿明'));
  assert not exists(select 1 from public.family_phonetic_corrections);
  perform set_config('request.jwt.claim.sub',stranger::text,true);
  assert not exists(select 1 from public.family_phonetic_corrections);
  begin
    perform public.ack_phonetic_corrections(pairing,999999999);
    raise exception 'stranger acked';
  exception when insufficient_privilege then null;
  end;
  perform set_config('request.jwt.claim.sub',elder::text,true);
  select id into strict through_id from public.family_phonetic_corrections
    where link_id=pairing and heard='阿民' and corrected='阿明';
  perform public.ack_phonetic_corrections(pairing,through_id);
  perform public.ack_phonetic_corrections(pairing,through_id);
  assert not exists(select 1 from public.family_phonetic_corrections);
  perform public.request_call_alias(pairing,'阿民');
  perform set_config('request.jwt.claim.sub',family::text,true);
  select id into strict pending from public.family_alias_requests where link_id=pairing;
  perform public.publish_and_learn_aliases(pairing,settings,1,array[pending],jsonb_build_object(pending::text,'阿明'));
  perform public.set_call_learning(pairing,null);
  perform set_config('request.jwt.claim.sub',elder::text,true);
  assert not exists(select 1 from public.family_phonetic_corrections);
  perform public.request_call_alias(pairing,'阿民');
  perform set_config('request.jwt.claim.sub',family::text,true);
  select id into strict pending from public.family_alias_requests where link_id=pairing;
  perform public.publish_and_learn_aliases(pairing,settings,1,array[pending],jsonb_build_object(pending::text,'阿名'));
  perform set_config('request.jwt.claim.sub',elder::text,true);
  assert not exists(select 1 from public.family_phonetic_corrections); -- not a published alias
  perform public.request_call_alias(pairing,'阿民');
  perform set_config('request.jwt.claim.sub',family::text,true);
  perform public.set_call_learning(pairing,false);
  select id into strict pending from public.family_alias_requests where link_id=pairing;
  perform public.publish_and_learn_aliases(pairing,settings,1,array[pending],jsonb_build_object(pending::text,'阿明'));
  perform set_config('request.jwt.claim.sub',elder::text,true);
  assert not exists(select 1 from public.family_phonetic_corrections);
end $$;
rollback;
