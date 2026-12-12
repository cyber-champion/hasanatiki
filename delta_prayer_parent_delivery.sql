-- Notify the parents of the pupil when a day first has a prayer awaiting approval.
alter table public.prayer_log add column if not exists parent_notified_at timestamptz;

create or replace function public.pray_mark(p_slug text, p_stoken text, p_day date, p_bit int, p_on boolean)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  g groups := _g(p_slug);
  s student_sessions := _swho(p_stoken);
  r prayer_log;
  next_mask int;
  had_pending boolean;
  queued boolean := false;
begin
  if s.group_id <> g.id or not _student_ok(g, s.student_id) then raise exception 'sauth'; end if;
  if p_day is null or p_day > _today() or p_day < _today() - 1
     or p_bit is null or p_bit not in (1, 2, 4, 8, 16) then raise exception 'bad_input'; end if;

  insert into prayer_log(group_id, student_id, day) values (g.id, s.student_id, p_day)
  on conflict (group_id, student_id, day) do nothing;
  select * into strict r from prayer_log
   where group_id = g.id and student_id = s.student_id and day = p_day for update;
  had_pending := (r.mask & ~r.ok) <> 0;
  next_mask := case when p_on then r.mask | p_bit
                    when (r.ok & p_bit) <> 0 then r.mask
                    else r.mask & ~p_bit end;
  if next_mask <> r.mask then
    update prayer_log set mask = next_mask, updated_at = now()
     where group_id = g.id and student_id = s.student_id and day = p_day returning * into r;
    if p_on and (not had_pending or r.parent_notified_at is null) and (r.mask & ~r.ok) <> 0
       and exists (select 1 from push_config)
       and exists (
         select 1 from push_subs sub
          where cardinality(sub.parent_token_hashes) > 0
            and _homework_parent_target(g.id, sub.parent_token_hashes, array[s.student_id])
       ) then
      insert into push_queue(group_id, to_parents, parent_students, title, body, url)
      values (g.id, true, array[s.student_id], 'Намаз на подтверждение',
              'Откройте кабинет родителя, чтобы посмотреть отметку ребёнка.', '#/parent');
      update prayer_log set parent_notified_at = now()
       where group_id = g.id and student_id = s.student_id and day = p_day;
      queued := true;
    end if;
  end if;
  return json_build_object('d', to_char(r.day, 'YYYY-MM-DD'), 'm', r.mask, 'ok', r.ok, 'notify', queued);
end $$;

create or replace function public._pray_rows(gid uuid, sid text, p_days int)
returns json language sql stable set search_path = public, extensions as $$
  select coalesce(json_agg(json_build_object(
    'd', to_char(day, 'YYYY-MM-DD'), 'm', mask, 'ok', ok, 'at', updated_at
  ) order by day desc), '[]'::json)
  from prayer_log
  where group_id = gid and student_id = sid
    and day > _today() - greatest(1, least(coalesce(p_days, 14), 60))
$$;

-- A confirmation from a second device can add to approvals made since its last refresh.
-- Preserve already recorded fractional points in the pupil's totals.
do $patch$
declare
  definition text := pg_get_functiondef('public.pray_confirm(text,text,date,int)'::regprocedure);
  patched text;
begin
  if strpos(definition, 'set ok = r.ok | (r.mask & p_mask)') > 0
     and strpos(definition, 'coalesce((st->>''x'')::numeric, 0) + gain') > 0
     and strpos(definition, 'coalesce((st->>''xp'')::numeric, 0) + gain') > 0 then return; end if;
  if strpos(definition, 'set ok = r.mask & p_mask') = 0
     or strpos(definition, 'coalesce((st->>''x'')::numeric, 0)::int + gain') = 0
     or strpos(definition, 'coalesce((st->>''xp'')::numeric, 0)::int + gain') = 0 then
    raise exception 'pray_confirm: current approval or reward expression has changed';
  end if;
  patched := replace(definition, 'set ok = r.mask & p_mask', 'set ok = r.ok | (r.mask & p_mask)');
  patched := replace(patched, 'coalesce((st->>''x'')::numeric, 0)::int + gain', 'coalesce((st->>''x'')::numeric, 0) + gain');
  patched := replace(patched, 'coalesce((st->>''xp'')::numeric, 0)::int + gain', 'coalesce((st->>''xp'')::numeric, 0) + gain');
  execute patched;
end $patch$;
