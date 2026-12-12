-- Shared students keep the same identifier in each group. The group still owns
-- its assignments, attendance, communications and ranking.
create schema if not exists hasanatiki_private;
revoke all on schema hasanatiki_private from public, anon, authenticated;

create table if not exists hasanatiki_private.shared_students (
  student_id text primary key,
  first_group uuid not null references public.groups(id) on delete cascade,
  second_group uuid not null references public.groups(id) on delete cascade,
  check (first_group < second_group)
);
revoke all on hasanatiki_private.shared_students from public, anon, authenticated;

create or replace function hasanatiki_private.shared_peer(p_group uuid, p_student text)
returns uuid language sql stable security definer set search_path = '' as $$
  select case when first_group = p_group then second_group else first_group end
  from hasanatiki_private.shared_students
  where student_id = p_student and p_group in (first_group, second_group)
$$;

create or replace function hasanatiki_private.mirror_student_record()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  peer_group uuid;
  row_data jsonb;
  assignments text;
  key_columns text;
  key_names text[];
begin
  if pg_trigger_depth() > 1 then return new; end if;
  if tg_op = 'UPDATE' and (new.group_id is distinct from old.group_id or new is not distinct from old) then return new; end if;
  peer_group := hasanatiki_private.shared_peer(new.group_id, new.student_id);
  if peer_group is null then return new; end if;

  key_names := array['group_id','student_id'] || tg_argv;
  select string_agg(format('%I', col), ', ') into key_columns from unnest(key_names) col;
  select string_agg(format('%1$I = excluded.%1$I', a.attname), ', ' order by a.attnum)
    into assignments from pg_catalog.pg_attribute a
   where a.attrelid = tg_relid and a.attnum > 0 and not a.attisdropped and not (a.attname = any(key_names));
  row_data := to_jsonb(new) || jsonb_build_object('group_id', peer_group);
  execute format(
    'insert into public.%1$I select (jsonb_populate_record(null::public.%1$I, $1)).* '
    'on conflict (%2$s) do update set %3$s',
    tg_table_name, key_columns, assignments
  ) using row_data;

  if tg_op = 'UPDATE' and tg_table_name in ('student_keys','parent_keys') then
    if to_jsonb(new)->'pin' is distinct from to_jsonb(old)->'pin' then
      if tg_table_name = 'student_keys' then
        update public.student_sessions set expires_at = now()
        where group_id = peer_group and student_id = new.student_id and expires_at > now();
      else
        update public.parent_sessions set expires_at = now()
        where group_id = peer_group and student_id = new.student_id and expires_at > now();
      end if;
    end if;
  end if;
  return new;
end $$;

create or replace function hasanatiki_private.profile_fields(student jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select coalesce(jsonb_object_agg(key, value), '{}'::jsonb)
  from jsonb_each(student)
  where key in ('xp','sur','av','g','seasonBest')
$$;

create or replace function hasanatiki_private.mirror_group_profile()
returns trigger language plpgsql security definer set search_path = '' as $$
declare member record; peer_group uuid; changed jsonb;
begin
  if pg_trigger_depth() > 1 or new.data->'students' is not distinct from old.data->'students' then
    return new;
  end if;
  for member in
    select s.student_id, e.value as current, prev.value as previous
    from hasanatiki_private.shared_students s
    join lateral (select value from jsonb_array_elements(new.data->'students') where value->>'id'=s.student_id) e on true
    join lateral (select value from jsonb_array_elements(old.data->'students') where value->>'id'=s.student_id) prev on true
    where new.id in (s.first_group, s.second_group)
  loop
    changed := hasanatiki_private.profile_fields(member.current);
    if changed is not distinct from hasanatiki_private.profile_fields(member.previous) then continue; end if;
    peer_group := hasanatiki_private.shared_peer(new.id, member.student_id);
    update public.groups peer
       set data = jsonb_set(peer.data, '{students}', (
          select jsonb_agg(case when e->>'id'=member.student_id then e || changed else e end order by pos)
          from jsonb_array_elements(peer.data->'students') with ordinality l(e, pos)
       )),
       version = peer.version + 1, updated_at = now()
     where peer.id = peer_group and exists (
       select 1 from jsonb_array_elements(peer.data->'students') e
       where e->>'id'=member.student_id and hasanatiki_private.profile_fields(e) is distinct from changed
     );
  end loop;
  return new;
end $$;

create or replace trigger shared_student_profile after update of data on public.groups
for each row execute function hasanatiki_private.mirror_group_profile();
create or replace trigger shared_lesson_progress after insert or update on public.lesson_progress
for each row execute function hasanatiki_private.mirror_student_record('course','lesson');
create or replace trigger shared_oasis_wallet after insert or update on public.wallets
for each row execute function hasanatiki_private.mirror_student_record();
create or replace trigger shared_oasis_city after insert or update on public.oasis_cities
for each row execute function hasanatiki_private.mirror_student_record();
create or replace trigger shared_student_key after insert or update on public.student_keys
for each row execute function hasanatiki_private.mirror_student_record();
create or replace trigger shared_parent_key after insert or update on public.parent_keys
for each row execute function hasanatiki_private.mirror_student_record();
create or replace trigger shared_student_avatar after insert or update on public.student_avatars
for each row execute function hasanatiki_private.mirror_student_record();
create or replace trigger shared_parent_limits after insert or update on public.parent_limits
for each row execute function hasanatiki_private.mirror_student_record();

create or replace function hasanatiki_private.lock_shared_student(p_group uuid, p_student text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if hasanatiki_private.shared_peer(p_group,p_student) is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('shared-profile:'||p_student,0));
  end if;
end $$;

-- Serialize completions from either classroom before looking up the previous stars.
create or replace function hasanatiki_private.lock_shared_lesson(p_token text)
returns void language plpgsql security definer set search_path = '' as $$
declare session_row public.student_sessions;
begin
  select * into session_row from public.student_sessions
  where token_hash=public._hash(p_token) and expires_at>now();
  if found then
    perform hasanatiki_private.lock_shared_student(session_row.group_id,session_row.student_id);
  end if;
end $$;

do $install$
declare source text; patched text; login_call regprocedure;
begin
  select pg_get_functiondef('public.lesson_done(text,text,text,text,text,integer,integer,integer)'::regprocedure) into source;
  if position('hasanatiki_private.lock_shared_lesson' in source)=0 then
    patched:=replace(source,'select * into g from groups where slug = lower(btrim(coalesce(p_slug, ''''))) for update;',
      'perform hasanatiki_private.lock_shared_lesson(p_stoken);' || E'\n  ' ||
      'select * into g from groups where slug = lower(btrim(coalesce(p_slug, ''''))) for update;');
    if patched=source then raise exception 'Cannot install shared lesson lock'; end if;
    patched:=replace(patched,
      'select coalesce(lpts, 0) into used from student_activity where group_id = g.id and student_id = s.student_id and day = _today();',
      'select coalesce(sum(lpts), 0) into used from student_activity ' ||
      'where group_id in (g.id, hasanatiki_private.shared_peer(g.id, s.student_id)) and student_id = s.student_id and day = _today();');
    execute patched;
  end if;
  select pg_get_functiondef('public._wauth(text,text)'::regprocedure) into source;
  if position('hasanatiki_private.lock_shared_student' in source)=0 then
    patched:=replace(source,'return s;',
      'perform hasanatiki_private.lock_shared_student(s.group_id,s.student_id);' || E'\n  return s;');
    if patched=source then raise exception 'Cannot install shared wallet lock'; end if;
    execute patched;
  end if;
  foreach login_call in array array['public.student_login(text,text,text)'::regprocedure,'public.parent_login(text,text,text)'::regprocedure] loop
    select pg_get_functiondef(login_call) into source;
    if position('hasanatiki_private.lock_shared_student' in source)=0 then
      patched:=replace(source,'g := _g(p_slug);',
        'g := _g(p_slug);' || E'\n  perform hasanatiki_private.lock_shared_student(g.id,p_student);');
      if patched=source then raise exception 'Cannot install shared PIN lock'; end if;
      execute patched;
    end if;
  end loop;
  select pg_get_functiondef('public.progress_save(text,text,text,text,integer,integer,integer)'::regprocedure) into source;
  if position('hasanatiki_private.shared_peer' in source)=0 then
    -- This older endpoint does not take a session. Shared progress uses lesson_done.
    patched:=replace(source,'  insert into lesson_progress as lp',
      '  if hasanatiki_private.shared_peer(g.id, p_student) is not null then raise exception ''sauth''; end if;' || E'\n' ||
      '  insert into lesson_progress as lp');
    if patched=source then raise exception 'Cannot protect linked progress from legacy writes'; end if;
    execute patched;
  end if;
  select pg_get_functiondef('public.wallet_history(text,text,text,text,text,integer)'::regprocedure) into source;
  if position('hasanatiki_private.shared_peer' in source)=0 then
    patched:=replace(source,'where group_id = g.id and student_id = sid',
      'where group_id in (g.id, case when not (v ? ''t'') then hasanatiki_private.shared_peer(g.id, sid) end) and student_id = sid');
    if patched=source then raise exception 'Cannot install shared wallet history'; end if;
    execute patched;
  end if;
  select pg_get_functiondef('public.student_move_group(text,text,text,text)'::regprocedure) into source;
  if position('hasanatiki_private.shared_peer' in source)=0 then
    patched:=replace(source,'  -- Lock both groups in the same order before touching their dependent rows.',
      '  if hasanatiki_private.shared_peer(source.id,p_student) is not null then raise exception ''student_move_collision''; end if;' || E'\n' ||
      '  -- Lock both groups in the same order before touching their dependent rows.');
    if patched=source then raise exception 'Cannot protect shared profiles from a full transfer'; end if;
    execute patched;
  end if;
end $install$;

-- A completed listen remains available for the original homework when the
-- child uses the other classroom. Credit is still recorded in the active group.
do $shared_listening$
declare source text; patched text;
begin
  select pg_get_functiondef('public.hw_list(text,text,text,text)'::regprocedure) into source;
  if position('hasanatiki_private.shared_peer' in source)=0 then
    patched:=replace(source,'where l.group_id = g.id and l.student_id = sid and l.sura = h.sura',
      'where l.group_id in (g.id, hasanatiki_private.shared_peer(g.id,sid)) and l.student_id = sid and l.sura = h.sura');
    patched:=replace(patched,'where l.group_id = g.id and l.sura = h.sura and l.at >= h.created_at group by l.student_id',
      'where l.group_id in (g.id, hasanatiki_private.shared_peer(g.id,l.student_id)) ' ||
      'and public._student_ok(g,l.student_id) and l.sura = h.sura and l.at >= h.created_at group by l.student_id');
    if patched=source then raise exception 'Cannot install shared homework listening progress'; end if;
    execute patched;
  end if;
  select pg_get_functiondef('public.listen_score(text,text,text,boolean)'::regprocedure) into source;
  if position('hasanatiki_private.shared_peer' in source)=0 then
    patched:=replace(source,'from listens where group_id = g.id and student_id = sid',
      'from listens where group_id in (g.id, hasanatiki_private.shared_peer(g.id,sid)) and student_id = sid');
    if patched=source then raise exception 'Cannot install shared listening history'; end if;
    execute patched;
  end if;
end $shared_listening$;

do $shared_listening_limit$
declare source text; patched text;
begin
  select pg_get_functiondef('public.listen_score(text,text,text,boolean)'::regprocedure) into source;
  if position('hasanatiki_private.lock_shared_student(g.id,sid)' in source)=0 then
    patched:=replace(source,'  perform pg_advisory_xact_lock(hashtext(g.id::text || sid));',
      '  perform hasanatiki_private.lock_shared_student(g.id,sid);' || E'\n' ||
      '  perform pg_advisory_xact_lock(hashtext(g.id::text || sid));');
    if patched=source then raise exception 'Cannot install shared listening lock'; end if;
    source:=patched;
    patched:=replace(source,
      'from jsonb_array_elements(coalesce(g.data->''log'', ''[]''::jsonb)) e',
      'from public.groups credited cross join lateral jsonb_array_elements(coalesce(credited.data->''log'', ''[]''::jsonb)) e');
    patched:=replace(patched,
      'where e->>''s'' = sid and e->>''k'' = ''listen''',
      'where credited.id in (g.id, hasanatiki_private.shared_peer(g.id,sid)) and e->>''s'' = sid and e->>''k'' = ''listen''');
    if patched=source then raise exception 'Cannot install shared listening limit'; end if;
    execute patched;
  end if;
end $shared_listening_limit$;
