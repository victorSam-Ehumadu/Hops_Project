-- ---------------------------------------------------------------------------
-- 0031 — refuse DROP TABLE and DROP COLUMN in public, unless deliberately
--        unlocked for the current session.
--
-- WHAT THIS ACTUALLY ACHIEVES, AND WHAT IT DOES NOT
--
-- Read this before quoting it as a security control, because the honest
-- description is narrower than it looks.
--
-- It DOES stop an accidental drop. A mistyped statement in the SQL editor,
-- a migration pasted twice, a `drop table profiles` meant for a scratch
-- database — all refused with a readable message, by the database itself,
-- regardless of who ran them. That is the realistic threat to a project
-- like this: the person most likely to destroy your data is you, at 2am,
-- the night before a demo.
--
-- It does NOT stop a determined owner. Whoever can create an event trigger
-- can drop one. Two statements and the guard is gone. If someone has owner
-- access they can remove this and then drop whatever they like, and no
-- amount of SQL changes that — an owner is an owner.
--
-- So: a seatbelt, not a vault. Do not tell anybody this makes the database
-- undroppable. The controls that actually resist a hostile owner are the
-- ones outside the database: who holds the Supabase account password,
-- whether MFA is on, and whether the backups in scripts/ are current and
-- verified.
--
-- MAY NOT BE PERMITTED. CREATE EVENT TRIGGER normally requires superuser.
-- The Supabase SQL editor runs as a role with elevated privileges and this
-- usually succeeds, but if it fails with "must be superuser to create an
-- event trigger", that is the platform's answer and not something to work
-- around. Nothing else in this file matters in that case.
--
-- ---------------------------------------------------------------------------
-- HOW TO RUN A MIGRATION THAT LEGITIMATELY DROPS SOMETHING
--
-- This repository has migrations that drop things on purpose — 0026 drops
-- profiles.email, and a future one may drop 0028's trigger. Blocking those
-- would make this guard something you disable permanently the first time
-- it gets in the way, which is worse than not having it.
--
-- So it is session-scoped and explicit. In the SQL editor, run:
--
--     set app.allow_ddl = 'on';
--     -- your migration here --
--     set app.allow_ddl = 'off';
--
-- The setting lasts only for that connection. A new SQL editor tab, or the
-- app, or anything else, starts locked again. You cannot forget to re-arm
-- it, because it re-arms itself.
-- ---------------------------------------------------------------------------

begin;

create or replace function public.hops_block_destructive_ddl()
returns event_trigger
language plpgsql
as $fn$
declare
  obj record;
begin
  -- The deliberate escape hatch. current_setting's second argument makes a
  -- missing setting return null instead of raising, so an ordinary session
  -- that has never heard of this setting is simply locked.
  if coalesce(current_setting('app.allow_ddl', true), 'off') = 'on' then
    return;
  end if;

  for obj in select * from pg_event_trigger_dropped_objects()
  loop
    -- Scoped to public, and to the two object types that lose DATA.
    --
    -- Dropping a function, a view, an index or a policy is recoverable by
    -- re-running a migration; this repository replaces functions
    -- constantly and blocking that would make every migration need the
    -- unlock. A table or a column takes the rows with it, and no amount
    -- of re-running SQL brings those back.
    if obj.schema_name = 'public'
       and obj.object_type in ('table', 'table column') then
      raise exception
        'Blocked by 0031: dropping % "%" would destroy data. If you mean '
        'it, run  set app.allow_ddl = ''on'';  first, in this same session.',
        obj.object_type, obj.object_identity
        using errcode = 'insufficient_privilege';
    end if;
  end loop;
end;
$fn$;

-- sql_drop fires after the objects are collected but before the drop is
-- committed, so raising here rolls the whole statement back. It covers
-- both DROP TABLE and ALTER TABLE ... DROP COLUMN, which is why a separate
-- guard for columns is not needed.
drop event trigger if exists hops_block_destructive_ddl;
create event trigger hops_block_destructive_ddl
  on sql_drop
  execute function public.hops_block_destructive_ddl();

commit;

-- ===========================================================================
-- AFTERWARDS — prove it works, then prove the escape hatch works.
-- ===========================================================================
--
--   1. It exists:
--        select evtname, evtenabled from pg_event_trigger;
--
--   2. It blocks a real drop. SAFE to run — it is refused, so nothing is
--      lost, and the error message is the proof:
--        create table public.zz_guard_test (id int);
--        alter table public.zz_guard_test drop column id;   -- expect: Blocked by 0031
--        drop table public.zz_guard_test;                   -- expect: Blocked by 0031
--
--   3. The escape hatch works, and cleans up the test table:
--        set app.allow_ddl = 'on';
--        drop table public.zz_guard_test;                   -- succeeds
--        set app.allow_ddl = 'off';
--
--   4. Confirm a NEW session starts locked: open a fresh SQL editor tab and
--      repeat step 2 without the set. It should be blocked again.
--
-- TO REMOVE IT ENTIRELY:
--        drop event trigger hops_block_destructive_ddl;
--        drop function public.hops_block_destructive_ddl();
-- (Which is also the honest demonstration of its limit.)
-- ===========================================================================
