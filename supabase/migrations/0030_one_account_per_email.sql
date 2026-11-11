-- ---------------------------------------------------------------------------
-- 0030 — one account per email address.
--
-- WHY
--
-- Three accounts were created with the same student email during testing.
-- That is not a bug in signup_hops_user; it is 0009 working as written.
--
-- 0009 dropped profiles_email_unique on purpose, so a handful of test
-- addresses could be shared across more devices than there were addresses
-- to go round. With no index, the INSERT raises no unique_violation, and
-- signup_hops_user's `exception when unique_violation` handler — the only
-- thing standing between a duplicate and a new account — never fires.
--
-- This is the same shape of failure 0020 fixed for usernames: an exception
-- handler guarding a constraint that had been removed underneath it.
--
-- WHAT THIS DOES
--
--   1. Refuses to run while duplicates exist, naming them.
--   2. Adds the unique index 0026 already drafted, on the blind index
--      rather than on the plaintext column.
--   3. Adds an EXPLICIT pre-check to signup_hops_user, so a duplicate is
--      refused by name rather than relying on the index raising.
--
-- WHY email_lookup AND NOT email
--
-- email_lookup is 0021's deterministic HMAC of the lowercased address, so
-- it is already the thing every lookup matches on, and it is case- and
-- normalisation-proof by construction. Indexing the plaintext column would
-- also quietly re-break 0026 — that migration drops `email`, and a
-- dependent index would make its `drop column ... restrict` fail.
--
-- Partial (`where email_lookup is not null`) so any legacy row without a
-- blind index is left alone rather than blocking the whole migration.
--
-- THE TEST ALLOWLIST IS NOT TOUCHED. kTestEmailAllowlist in
-- password_policy.dart and v_allowlist in 0021 both still let those
-- addresses past the DOMAIN rule. That is a different rule from "one
-- account each", and after this migration an allowlisted address gets
-- exactly one account like everybody else — which is the intent.
-- ---------------------------------------------------------------------------

begin;

-- ---------------------------------------------------------------------------
-- 1. Refuse to proceed if duplicates already exist.
--
-- `create unique index` against a column that already holds duplicates
-- fails with a bare "could not create unique index" and the offending
-- value, which tells you nothing about what to do. Deciding which of three
-- accounts to keep is a judgement — one may hold reports, another may be
-- the one actually in use — so no migration here deletes an account.
-- ---------------------------------------------------------------------------
do $$
declare
  v_dupes text;
begin
  select string_agg(format('%s (%s accounts)', d.addr, d.n), ', ')
    into v_dupes
    from (
      select coalesce(p.email, '(encrypted only)') as addr, count(*) as n
        from public.profiles p
       where p.email_lookup is not null
       group by p.email_lookup, p.email
      having count(*) > 1
    ) d;

  if v_dupes is not null then
    raise exception
      'Cannot add the email uniqueness index: these addresses already have more than one account: %. Decide which to keep, delete the rest, then re-run this migration. To list them: select id, username, email, created_at from public.profiles where email_lookup in (select email_lookup from public.profiles where email_lookup is not null group by email_lookup having count(*) > 1) order by email, created_at;',
      v_dupes;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. The index 0026 drafted.
-- ---------------------------------------------------------------------------
create unique index if not exists profiles_email_lookup_unique
  on public.profiles (email_lookup)
  where email_lookup is not null;

-- ---------------------------------------------------------------------------
-- 3. An explicit check in signup, not just a caught violation.
--
-- 0020 made exactly this change for usernames, and the reasoning carries
-- over unchanged: relying solely on the index means the check silently
-- stops existing the moment somebody drops the index again — which is how
-- this bug arrived in the first place. Belt and braces, with the index as
-- the real guarantee and the check as the readable error.
--
-- Everything else in this function is 0026's definition, unchanged. It
-- writes email_encrypted and email_lookup; 0028's
-- profiles_sync_email_plaintext trigger derives the plaintext column from
-- the ciphertext, so `email` is populated without this function naming it.
-- ---------------------------------------------------------------------------
create or replace function public.signup_hops_user(
  p_username text,
  p_email text,
  p_public_key text,
  p_password_hash text,
  p_password_salt text
) returns table (id uuid, hops_token text, token_expires_at timestamptz)
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_id uuid := gen_random_uuid();
  v_token text := gen_random_uuid()::text;
  v_expires timestamptz := (now() at time zone 'utc') + interval '24 hours';
  v_constraint text;
  v_email text := lower(trim(coalesce(p_email, '')));
begin
  if p_username is null or char_length(p_username) < 3 or char_length(p_username) > 20 then
    raise exception 'invalid_username' using errcode = '22023';
  end if;
  if public.is_reserved_username(p_username) then
    raise exception 'username_reserved' using errcode = '22023';
  end if;
  if v_email = '' or v_email !~ '^[^\s@]+@[^\s@]+\.[^\s@]+$' then
    raise exception 'invalid_email' using errcode = '22023';
  end if;
  -- The institutional restriction. Distinct error code so the client can
  -- say which rule was broken rather than showing a generic failure.
  if not public.is_allowed_account_email(v_email) then
    raise exception 'email_domain_not_allowed' using errcode = '22023';
  end if;

  if exists (
    select 1 from public.profiles p where lower(p.username) = lower(p_username)
  ) then
    raise exception 'username_taken' using errcode = '23505';
  end if;

  -- THE NEW CHECK (0030). Matched on the blind index, so it tests exactly
  -- what profiles_email_lookup_unique enforces — comparing the plaintext
  -- column instead would disagree with the index on any row that has
  -- ciphertext but no plaintext.
  --
  -- Explicit rather than relying on the index to raise, for the same
  -- reason 0020 added one for usernames: an exception handler guarding a
  -- constraint that has been dropped underneath it silently stops being a
  -- check at all, which is exactly how duplicate emails got in.
  if exists (
    select 1 from public.profiles p
     where p.email_lookup = public.email_blind_index(v_email)
  ) then
    raise exception 'email_taken' using errcode = '23505';
  end if;

  insert into public.profiles (
    id, username, email_encrypted, email_lookup,
    public_key, password_hash, password_salt, hops_token, token_expires_at)
  values (
    v_id, p_username,
    public.encrypt_email(v_email), public.email_blind_index(v_email),
    p_public_key, p_password_hash, coalesce(p_password_salt, ''), v_token, v_expires);

  return query select v_id, v_token, v_expires;
exception
  when unique_violation then
    get stacked diagnostics v_constraint = constraint_name;
    -- profiles_email_unique was dropped by 0009 and its blind-index
    -- equivalent is not created by this migration, so the email branch is
    -- currently unreachable. Both names are tested so that reverting 0009
    -- needs no change here.
    if v_constraint in ('profiles_email_unique', 'profiles_email_lookup_unique') then
      raise exception 'email_taken' using errcode = '23505';
    else
      raise exception 'username_taken' using errcode = '23505';
    end if;
  when check_violation then
    get stacked diagnostics v_constraint = constraint_name;
    if v_constraint = 'profiles_username_not_reserved' then
      raise exception 'username_reserved' using errcode = '22023';
    else
      raise;
    end if;
end;
$fn$;

commit;

-- ===========================================================================
-- AFTERWARDS
-- ===========================================================================
--
--   1. The index exists:
--        select indexname from pg_indexes
--        where tablename = 'profiles' and indexname = 'profiles_email_lookup_unique';
--
--   2. No duplicates remain:
--        select email, count(*) from public.profiles
--        where email_lookup is not null
--        group by email_lookup, email having count(*) > 1;
--      Expect no rows.
--
--   3. In the app: sign up twice with the same address. The second attempt
--      should say "An account already exists with that email address"
--      rather than creating a third account.
-- ===========================================================================
