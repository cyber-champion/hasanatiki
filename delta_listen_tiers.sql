-- Count accepted playbacks since midnight in the existing group scoring timezone.
-- Normal playback and repeat mode share the daily threshold.
set local lock_timeout = '8s';

alter table public.student_activity
  alter column lspts type numeric(9,2);

create index if not exists listens_student_at_idx on public.listens (group_id, student_id, at);

create or replace function public.listen_score(p_slug text, p_stoken text, p_sura text, p_rep boolean default false)
returns json
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  g groups;
  sid text;
  seconds int;
  last_play timestamptz;
  minimum_gap int;
  peer uuid;
  score_day date := _today();
  day_start timestamptz := score_day::timestamp at time zone 'Europe/Samara';
  played_today int;
  sura_total int;
  rew jsonb;
  threshold int;
  normal_rate numeric;
  lower_rate numeric;
  points numeric;
  student_pos int;
  student jsonb;
  data_before jsonb;
  log_entry jsonb;
  student_q_before numeric;
  listened_points_after numeric;
  wallet_rounding_delta int;
begin
  g := _g(p_slug);
  sid := _actor(g, null, p_stoken)->>'s';
  if sid is null then raise exception 'sauth'; end if;
  select secs into seconds from sura_secs where sura = p_sura;
  if seconds is null then raise exception 'not_found'; end if;

  perform hasanatiki_private.lock_shared_student(g.id, sid);
  perform pg_advisory_xact_lock(hashtext(g.id::text || sid));
  peer := hasanatiki_private.shared_peer(g.id, sid);
  select max(at) into last_play from listens
   where group_id in (g.id, peer) and student_id = sid;
  minimum_gap := greatest(3, floor(seconds * case when coalesce(p_rep, false) then 1.5 else 0.9 end)::int);
  if last_play is not null and now() - last_play < make_interval(secs => minimum_gap) then
    return json_build_object('ok', false, 'why', 'too_fast');
  end if;

  select count(*) into played_today from listens
   where group_id in (g.id, peer) and student_id = sid and at >= day_start;
  insert into listens(group_id, student_id, sura) values (g.id, sid, p_sura);
  select count(*) into sura_total from listens
   where group_id in (g.id, peer) and student_id = sid and sura = p_sura;

  rew := case when jsonb_typeof(g.data->'rew') = 'object' then g.data->'rew' else '{}'::jsonb end;
  threshold := case when rew->>'lc' ~ '^[0-9]+([.][0-9]+)?$'
                    then round(least(10000, (rew->>'lc')::numeric))::int else 50 end;
  lower_rate := case when rew->>'la' ~ '^[0-9]+([.][0-9]+)?$'
                    then round(least(10, (rew->>'la')::numeric) * 4) / 4 else 0.25 end;
  normal_rate := case when coalesce(p_rep, false)
                      then case when rew->>'lr' ~ '^[0-9]+([.][0-9]+)?$' then (rew->>'lr')::numeric else 1 end
                      else case when rew->>'ls' ~ '^[0-9]+([.][0-9]+)?$' then (rew->>'ls')::numeric else 0.5 end end;
  normal_rate := round(least(10, normal_rate) * 2) / 2;
  points := case when played_today >= threshold then least(normal_rate, lower_rate) else normal_rate end;

  if points > 0 then
    insert into student_activity as sa(group_id, student_id, day, lspts)
      values (g.id, sid, score_day, points)
      on conflict (group_id, student_id, day) do update set lspts = sa.lspts + points;

    select * into g from groups where id = g.id for update;
    select (item.ord - 1)::int into student_pos
      from jsonb_array_elements(g.data->'students') with ordinality item(student, ord)
     where item.student->>'id' = sid limit 1;
    if student_pos is null or not _student_ok(g, sid) then raise exception 'sauth'; end if;

    data_before := g.data;
    student := data_before->'students'->student_pos;
    student_q_before := coalesce((student->>'q')::numeric, 0);
    student := student || jsonb_build_object(
      'q', student_q_before + points, 'xp', coalesce((student->>'xp')::numeric, 0) + points
    );
    log_entry := jsonb_build_object(
      'id', encode(extensions.gen_random_bytes(6), 'hex'), 's', sid, 't', 'q', 'v', points, 'k', 'listen',
      'g', encode(extensions.gen_random_bytes(6), 'hex'),
      'note', (case when coalesce(p_rep, false) then '🎧 Повторял за чтецом: ' else '🎧 Прослушал суру ' end) || p_sura,
      'd', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')
    );
    data_before := jsonb_set(data_before, '{log}', jsonb_build_array(log_entry) ||
      case when jsonb_typeof(data_before->'log') = 'array' then data_before->'log' else '[]'::jsonb end);
    if mod(points, 0.5) <> 0 then
      data_before := jsonb_set(data_before, '{quarterListenPoints}', 'true'::jsonb);
    end if;
    data_before := jsonb_set(data_before, array['students', student_pos::text], student);

    -- Mosque credits use whole points. Keep this home award from shifting their balance by rounding.
    if exists (select 1 from wallets where group_id = g.id and student_id = sid and mosque_base is not null) then
      select coalesce(sum(lspts), 0) into listened_points_after
        from student_activity where group_id = g.id and student_id = sid;
      wallet_rounding_delta := round(student_q_before + points) - round(student_q_before)
                              - round(listened_points_after) + round(listened_points_after - points);
      if wallet_rounding_delta <> 0 then
        update wallets set mosque_base = mosque_base + wallet_rounding_delta
         where group_id = g.id and student_id = sid and mosque_base is not null;
      end if;
    end if;

    update groups set data = data_before, version = version + 1, updated_at = now() where id = g.id;
  end if;
  return json_build_object('ok', true, 'total', sura_total, 'points', points);
end $$;

-- Old teacher tabs round the whole group snapshot to half points.
-- Once quarter-point awards exist, save them only with the updated client.
CREATE OR REPLACE FUNCTION public.group_save(p_token text, p_slug text, p_data jsonb, p_version integer)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare t teachers := _who(p_token); g groups; nv int;
begin
  select * into g from groups where slug = lower(trim(p_slug));
  if not found then raise exception 'not_found'; end if;
  if not _can(t, g.id) then raise exception 'forbidden'; end if;
  if p_data is null or jsonb_typeof(p_data) <> 'object' then raise exception 'bad_input'; end if;
  if length(p_data::text) > 900000 then raise exception 'too_large'; end if;
  if g.data->'quarterListenPoints' = 'true'::jsonb and not coalesce((p_data->'rew') ? 'la', false) then
    raise exception 'refresh_listen_points';
  end if;
  update groups set data = p_data, version = version + 1, updated_at = now(), updated_by = t.id
   where id = g.id and version = p_version
  returning version into nv;
  if nv is null then
    select * into g from groups where id = g.id;
    return json_build_object('ok', false, 'conflict', true, 'version', g.version, 'data', g.data);
  end if;
  return json_build_object('ok', true, 'version', nv);
end $function$;
