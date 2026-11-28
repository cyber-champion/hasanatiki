-- ---------- Экономика 2: финики за баллы в мечети, прощённый пропуск серии, прослушивание до 10 баллов в день ----------
-- Применять после delta_motiv.sql, delta_listen.sql, delta_lim2.sql, delta_plim.sql
alter table wallets add column if not exists mosque_base int;
alter table wallets add column if not exists mosque_paid int not null default 0;
alter table wallets add column if not exists freeze_at date;
alter table student_activity add column if not exists lspts int not null default 0;

-- баллы, заработанные дома (уроки, прослушивание с этого обновления, подтверждённые намазы)
create or replace function _home_pts(g uuid, sid text) returns int
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select sum(lpts + lspts) from student_activity where group_id = g and student_id = sid), 0)::int
       + coalesce((select sum(_bits(paid)) from prayer_log where group_id = g and student_id = sid), 0)::int
$$;

-- 2 финика за каждый новый балл от учителя (в мечети и за домашку). Старые баллы не пересчитываются.
create or replace function _mosque_credit(g uuid, sid text) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare w wallets; st jsonb; m int; due int;
begin
  w := _wallet(g, sid);
  select e.v into st from groups gg, jsonb_array_elements(gg.data->'students') e(v) where gg.id = g and e.v->>'id' = sid limit 1;
  if st is null then return 0; end if;
  m := coalesce((st->>'n')::numeric, 0)::int + coalesce((st->>'q')::numeric, 0)::int + coalesce((st->>'x')::numeric, 0)::int - _home_pts(g, sid);
  if w.mosque_base is null then
    update wallets set mosque_base = m, mosque_paid = 0 where group_id = g and student_id = sid;
    return 0;
  end if;
  due := m - w.mosque_base - w.mosque_paid;
  if due <= 0 then return 0; end if;
  due := least(due, 100);
  update wallets set dates = dates + due * 2, earned = earned + due * 2, mosque_paid = mosque_paid + due, updated_at = now()
   where group_id = g and student_id = sid;
  insert into wallet_log (group_id, student_id, kind, dates, pearls, note) values (g, sid, 'mosque_pts', due * 2, 0, 'баллы в мечети: ' || due);
  return due * 2;
end $$;

create or replace function wallet_get(p_slug text, p_stoken text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare s student_sessions; w wallets; t json; mc int;
begin
  s := _wauth(p_slug, p_stoken);
  mc := _mosque_credit(s.group_id, s.student_id);
  w := _wallet(s.group_id, s.student_id);
  select json_build_object('l', coalesce(lessons, 0), 's', coalesce(secs, 0)) into t from student_activity
   where group_id = s.group_id and student_id = s.student_id and day = _today();
  return (_wjson(w)::jsonb || jsonb_build_object('plim', _plim(s.group_id, s.student_id), 'today', coalesce(t, '{"l":0,"s":0}'::json), 'mcredit', mc))::json;
end $$;

create or replace function _wallet_lesson(g uuid, sid text, p_stars int, p_correct int, p_old int) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare w wallets; gain int; pr int := 0; ch int := 0; td date := _today(); room int; note text := ''; sb int := 0; newday boolean;
begin
  w := _wallet(g, sid);
  insert into student_activity as a (group_id, student_id, day, lessons) values (g, sid, _today(), 1)
    on conflict (group_id, student_id, day) do update set lessons = a.lessons + 1;
  if w.day is distinct from td then w.day := td; w.day_dates := 0; end if;
  gain := greatest(0, coalesce(p_correct, 0)) + greatest(0, p_stars) * 2;
  room := greatest(0, 80 - w.day_dates);
  gain := least(gain, room);
  newday := w.last_day is distinct from td;
  -- серия дней
  -- один пропущенный день в неделю прощается: серия не сгорает
  if w.last_day = td - 2 and (w.freeze_at is null or w.freeze_at <= td - 7) then w.last_day := td - 1; w.freeze_at := td; end if;
  if w.last_day is null or w.last_day < td - 1 then w.streak := 1;
  elsif w.last_day = td - 1 then w.streak := w.streak + 1;
    if w.streak % 3 = 0 then pr := pr + 1; note := 'серия ' || w.streak || ' дн.'; end if;
  end if;
  -- бонус за серию: 2 финика за каждый день подряд, не больше 14 (вне дневного лимита)
  if newday and w.streak >= 2 then sb := least(w.streak, 7) * 2; end if;
  w.last_day := td;
  if p_stars >= 1 then
    w.lessons := w.lessons + 1;
    if w.lessons % 3 = 0 then ch := 1; end if;
    if w.lessons % 5 = 0 then pr := pr + 1; end if;
  end if;
  update wallets set dates = dates + gain + sb, pearls = pearls + pr, chests = chests + ch, lessons = w.lessons,
         streak = w.streak, last_day = w.last_day, freeze_at = w.freeze_at, day = w.day, day_dates = w.day_dates + gain,
         earned = earned + gain + sb, updated_at = now()
   where group_id = g and student_id = sid returning * into w;
  if gain > 0 or pr > 0 then
    insert into wallet_log (group_id, student_id, kind, dates, pearls, note) values (g, sid, 'lesson', gain, pr, nullif(note, ''));
  end if;
  if sb > 0 then
    insert into wallet_log (group_id, student_id, kind, dates, pearls, note) values (g, sid, 'streak', sb, 0, 'серия ' || w.streak || ' дн.');
  end if;
  return json_build_object('dates', gain + sb, 'pearls', pr, 'chest', ch, 'streak', case when sb > 0 then w.streak else 0 end, 'sdates', sb, 'wallet', _wjson(w));
end $$;


create or replace function listen_score(p_slug text, p_stoken text, p_sura text, p_rep boolean default false) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare g groups; a jsonb; sid text; sec int; last timestamptz; n int; pts int := 0; today int; idx int; st jsonb; d jsonb; entry jsonb; need int;
begin
  g := _g(p_slug); a := _actor(g, null, p_stoken); sid := a->>'s';
  if sid is null then raise exception 'sauth'; end if;
  select secs into sec from sura_secs where sura = p_sura;
  if sec is null then raise exception 'not_found'; end if;
  perform pg_advisory_xact_lock(hashtext(g.id::text || sid));
  select max(at) into last from listens where group_id = g.id and student_id = sid;
  need := greatest(3, floor(sec * (case when coalesce(p_rep, false) then 1.5 else 0.9 end))::int);
  if last is not null and now() - last < make_interval(secs => need) then
    return json_build_object('ok', false, 'why', 'too_fast');
  end if;
  if (select count(*) from listens where group_id = g.id and student_id = sid and at > now() - interval '1 day') >= 300 then
    return json_build_object('ok', false, 'why', 'limit');
  end if;
  insert into listens(group_id, student_id, sura) values (g.id, sid, p_sura);
  select count(*) into n from listens where group_id = g.id and student_id = sid and sura = p_sura;
  -- баллы за прослушивание, с дневным пределом
  select coalesce(sum((e->>'v')::int), 0) into today
    from jsonb_array_elements(coalesce(g.data->'log', '[]'::jsonb)) e
   where e->>'s' = sid and e->>'k' = 'listen' and (e->>'d')::timestamptz > date_trunc('day', now() at time zone 'Europe/Samara') at time zone 'Europe/Samara';
  pts := least(case when coalesce(p_rep, false) then 2 else 1 end, greatest(0, 10 - today));
  if pts > 0 then
    insert into student_activity as sa (group_id, student_id, day, lspts) values (g.id, sid, _today(), pts)
      on conflict (group_id, student_id, day) do update set lspts = sa.lspts + pts;
    select * into g from groups where id = g.id for update;
    select (e.ord - 1)::int into idx from jsonb_array_elements(g.data->'students') with ordinality as e(v, ord) where e.v->>'id' = sid limit 1;
    if idx is not null then
      st := g.data->'students'->idx; d := g.data;
      if d->'log' is null or jsonb_typeof(d->'log') <> 'array' then d := jsonb_set(d, '{log}', '[]'::jsonb); end if;
      st := st || jsonb_build_object('q', coalesce((st->>'q')::numeric, 0)::int + pts, 'xp', coalesce((st->>'xp')::numeric, 0)::int + pts);
      entry := jsonb_build_object('id', encode(extensions.gen_random_bytes(6), 'hex'), 's', sid, 't', 'q', 'v', pts, 'k', 'listen',
                                  'g', encode(extensions.gen_random_bytes(6), 'hex'),
                                  'note', (case when coalesce(p_rep, false) then '🎧 Повторял за чтецом: ' else '🎧 Прослушал суру ' end) || p_sura,
                                  'd', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
      d := jsonb_set(jsonb_set(d, '{log}', jsonb_build_array(entry) || (d->'log')), array['students', idx::text], st);
      update groups set data = d, version = version + 1, updated_at = now() where id = g.id;
    else pts := 0;
    end if;
  end if;
  return json_build_object('ok', true, 'total', n, 'points', pts);
end $$;
revoke all on function listen_score(text, text, text, boolean) from public;
grant execute on function listen_score(text, text, text, boolean) to anon, authenticated;

revoke all on function _home_pts(uuid, text), _mosque_credit(uuid, text) from public, anon, authenticated;
revoke all on function wallet_get(text, text), listen_score(text, text, text, boolean) from public;
grant execute on function wallet_get(text, text), listen_score(text, text, text, boolean) to anon, authenticated;
notify pgrst, 'reload schema';
