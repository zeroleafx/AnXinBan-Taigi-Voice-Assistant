-- Called with the user's bearer token, never a caller-supplied account id.
-- Google users must sign in again if the session is old. Anonymous elders
-- cannot reauthenticate after logout, but must still own a live session.
create function public.account_deletion_identity()
returns uuid language sql stable security definer set search_path = '' as $$
  select s.user_id
  from auth.sessions s join auth.users u on u.id = s.user_id
  where s.user_id = auth.uid()
    and s.id::text = auth.jwt()->>'session_id'
    and (s.not_after is null or s.not_after > now())
    and (u.is_anonymous or s.created_at >= now() - interval '10 minutes')
$$;
revoke all on function public.account_deletion_identity() from public, anon;
grant execute on function public.account_deletion_identity() to authenticated;

-- Owner/elder rows and dependent link records already cascade. The limiter
-- uses a text bucket instead of a foreign key. Leave shared IP buckets alone.
create function public.remove_personal_pairing_bucket()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  delete from public.pairing_attempt_windows where bucket = 'user:' || old.id::text;
  return old;
end;
$$;
revoke all on function public.remove_personal_pairing_bucket() from public, anon, authenticated;
create trigger remove_personal_pairing_bucket after delete on auth.users
for each row execute function public.remove_personal_pairing_bucket();
