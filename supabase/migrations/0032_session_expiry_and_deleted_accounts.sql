-- ---------------------------------------------------------------------------
-- 0032 — a session that ends, and a deleted account that logs out.
--
-- TWO HOLES, ONE CAUSE
--
-- get_my_status returned an EMPTY RESULT in two very different situations:
-- no row matched the token (account deleted, or token rotated by a sign-in
-- elsewhere), and the token had expired. AccountStandingStore.refresh
-- treats "no exception" as AccountStanding.ok and calls clear(), wiping
-- any stored verdict.
--
-- So deleting someone's account did not log them out. The next poll came
-- back empty, the client read that as good standing, and the app carried
-- on as if nothing had happened.
--
-- Both cases now raise, with distinct codes the client can act on:
--   invalid_session  — this session does not exist. Sign out.
--   session_expired  — it ran out. Sign out and ask for a sign-in.
--
-- Raised AFTER the ban and suspension checks, so somebody whose token has
-- also expired is still told they were banned rather than just logged out.
--
-- SESSION LIFETIME: 24 HOURS -> 7 DAYS
--
-- Longer, but for the first time actually ENFORCED — until now an expired
-- token changed nothing a user could notice, because the client ignored
-- the empty result. Expiry is what closes the "stay off wifi and keep
-- using the app" gap: a device that never connects cannot learn it was
-- banned, but its session still runs out, and then it has to sign in,
-- and the sign-in is refused.
--
-- Seven days rather than one is a deliberate trade for an offline-first
-- safety app. Re-authenticating needs network, and a daily forced sign-in
-- would mean a student off wifi for a day has no Emergency Flare. A week
-- bounds the window a moderated account can keep running while costing
-- almost nobody an unexpected sign-in.
--
-- NOT A SLIDING WINDOW. The clock starts at sign-in and is never extended
-- by activity, which is the point: a sliding window would let an active
-- banned user stay signed in forever, which is exactly the behaviour being
-- removed.
--
-- The three issuing functions below are spliced from their latest
-- definitions with only the interval changed — retyping a live function
-- from memory is how 0029 and 0030 both went wrong.
-- ---------------------------------------------------------------------------

begin;

-- ── get_my_status ────────────────────────────────────────────────────
create or replace function public.get_my_status(
  p_hops_token text
) returns table (role text, admin_title text, unread_notifications bigint)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row public.profiles%rowtype;
begin
  select * into v_row from public.profiles p where p.hops_token = p_hops_token;
  if not found then
    -- RAISES now, where it used to return an empty result.
    --
    -- No row matches this token for one of two reasons: the account was
    -- deleted, or a sign-in elsewhere rotated the token. Both mean this
    -- device is holding a session that no longer exists.
    --
    -- Returning empty made that indistinguishable from "all fine", and
    -- AccountStandingStore.refresh read "no exception" as good standing
    -- and CLEARED any stored verdict. So deleting an account left the
    -- user signed in and using the app, which is the bug this fixes.
    raise exception 'invalid_session' using errcode = '28000';
  end if;

  if v_row.banned then
    raise exception 'account_banned' using errcode = '42501', detail = coalesce(v_row.ban_reason, '');
  end if;

  if v_row.suspended_until is not null and v_row.suspended_until > (now() at time zone 'utc') then
    raise exception 'account_suspended'
      using errcode = '42501',
            detail = to_char(v_row.suspended_until, 'YYYY-MM-DD') ||
                     coalesce(' — ' || v_row.suspension_reason, '');
  end if;

  if v_row.token_expires_at is null or v_row.token_expires_at <= (now() at time zone 'utc') then
    -- Also raises now. A session that has run out is not good standing,
    -- and the client needs to know the difference so it can ask for a
    -- sign-in rather than carrying on with a dead token.
    --
    -- This is what makes a fixed session lifetime an ENFORCEMENT
    -- mechanism: a banned or suspended account that simply stays offline
    -- is eventually stopped by its own session expiring, instead of
    -- running indefinitely on a verdict it never received.
    --
    -- Deliberately AFTER the ban and suspension checks above, so an
    -- expired token still reports the real verdict rather than a generic
    -- expiry — the user is told why, not just that they are out.
    raise exception 'session_expired' using errcode = '28000';
  end if;

  return query
    select v_row.role, v_row.admin_title,
           (select count(*) from public.user_notifications n
             where n.recipient_id = v_row.id and n.read = false);
end;
$$;

-- ── signin_hops_user (from migrations\0020_username_uniqueness_and_standing_enforcement.sql, interval only) ──
create or replace function public.signin_hops_user(
  p_username text,
  p_password_hash text
) returns table (
  id uuid, username text, public_key text, hops_token text,
  token_expires_at timestamptz, role text, admin_title text
)
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_row public.profiles%rowtype;
  v_token text := gen_random_uuid()::text;
  v_expires timestamptz;
begin
  select * into v_row from public.profiles p where p.username = p_username;

  if not found or v_row.password_hash is distinct from p_password_hash then
    return; -- empty result set — client treats as invalid credentials
  end if;

  if v_row.banned then
    raise exception 'account_banned' using errcode = '28000', detail = coalesce(v_row.ban_reason, '');
  end if;

  if v_row.suspended_until is not null and v_row.suspended_until > (now() at time zone 'utc') then
    raise exception 'account_suspended'
      using errcode = '28000',
            detail = to_char(v_row.suspended_until, 'YYYY-MM-DD') ||
                     coalesce(' — ' || v_row.suspension_reason, '');
  end if;

  v_expires := (now() at time zone 'utc')
    + case when v_row.role = 'admin' then interval '90 days' else interval '7 days' end;

  -- profiles.id qualified deliberately — see 0008's note: the RETURNS
  -- TABLE column named "id" is in scope as a variable, so a bare
  -- `where id = v_row.id` is error 42702, not a warning.
  update public.profiles
    set hops_token = v_token, token_expires_at = v_expires
    where public.profiles.id = v_row.id;

  return query
    select v_row.id, v_row.username, v_row.public_key, v_token, v_expires,
           v_row.role, v_row.admin_title;
end;
$fn$;

-- ── signin_hops_user_by_email (from migrations\0026_retire_plaintext_email.sql, interval only) ──
create or replace function public.signin_hops_user_by_email(
  p_email text,
  p_password_hash text
) returns table (
  id uuid, username text, public_key text, hops_token text,
  token_expires_at timestamptz, role text, admin_title text, email_verified boolean
)
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_row public.profiles%rowtype;
  v_token text := gen_random_uuid()::text;
  v_expires timestamptz;
begin
  -- Matches email AND password together — see 0009: with duplicate emails
  -- allowed for testing, this is what picks the right account instead of
  -- an arbitrary one sharing the address.
  select * into v_row
    from public.profiles p
    where p.email_lookup = public.email_blind_index(p_email)
      and p.password_hash = p_password_hash;

  if not found then
    return; -- empty result set — client treats as invalid credentials
  end if;

  if v_row.banned then
    raise exception 'account_banned' using errcode = '28000', detail = coalesce(v_row.ban_reason, '');
  end if;

  if v_row.suspended_until is not null and v_row.suspended_until > (now() at time zone 'utc') then
    raise exception 'account_suspended'
      using errcode = '28000',
            detail = to_char(v_row.suspended_until, 'YYYY-MM-DD') ||
                     coalesce(' — ' || v_row.suspension_reason, '');
  end if;

  v_expires := (now() at time zone 'utc')
    + case when v_row.role = 'admin' then interval '90 days' else interval '7 days' end;

  update public.profiles
    set hops_token = v_token, token_expires_at = v_expires
    where public.profiles.id = v_row.id;

  return query select v_row.id, v_row.username, v_row.public_key, v_token, v_expires,
    v_row.role, v_row.admin_title, v_row.email_verified;
end;
$fn$;

-- ── signup_hops_user (from migrations\0030_one_account_per_email.sql, interval only) ──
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
  v_expires timestamptz := (now() at time zone 'utc') + interval '7 days';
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
--   1. A live session still works:
--        select * from public.get_my_status('<a current hops_token>');
--      Expect one row.
--
--   2. An unknown token now RAISES instead of returning nothing:
--        select * from public.get_my_status('not-a-real-token');
--      Expect: invalid_session
--
--   3. New sessions last 7 days:
--        select username, token_expires_at - (now() at time zone 'utc')
--        from public.profiles order by created_at desc limit 3;
--      Existing sessions keep whatever they were issued; only sign-ins
--      from here on get the longer window.
--
--   4. In the app: delete a test account from the admin app while that
--      phone is signed in and online. Within one poll it should land on
--      the sign-in screen rather than carrying on.
-- ===========================================================================
