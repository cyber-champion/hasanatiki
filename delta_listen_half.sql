-- Прослушивание суры: 0,5 балла, повтор за чтецом (с паузами после аятов): 1 балл (было 1 и 2). Размер начисления и дневной потолок теперь задаёт учитель:
-- ⚙️ Ещё → 💰 Начисления (хранится в groups.data->'rew': ls — за прослушивание, lr — за повтор за чтецом, lc — потолок баллов в день).
-- Если настройки ещё нет — берутся 0,5 / 1 / 50.
-- Выполнять в Supabase → SQL Editor → Run. Безопасно запускать повторно.

-- 1) Дробные баллы: суточный счётчик баллов за прослушивание теперь с десятыми
alter table student_activity alter column lspts type numeric(8,1) using lspts::numeric;

-- 2) Начисление за прослушивание
create or replace function listen_score(p_slug text, p_stoken text, p_sura text, p_rep boolean default false) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare g groups; a jsonb; sid text; sec int; last timestamptz; n int; pts numeric := 0; today numeric; idx int; st jsonb; d jsonb; entry jsonb; need int;
        rw jsonb; per numeric; cap numeric;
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
  -- настройки учителя (с запасными значениями)
  rw := case when jsonb_typeof(g.data->'rew') = 'object' then g.data->'rew' else '{}'::jsonb end;
  per := case when coalesce(p_rep, false)
              then case when rw->>'lr' ~ '^[0-9]+(\.[0-9]+)?$' then (rw->>'lr')::numeric else 1 end
              else case when rw->>'ls' ~ '^[0-9]+(\.[0-9]+)?$' then (rw->>'ls')::numeric else 0.5 end end;
  per := round(round(least(10, greatest(0, per)) * 2) / 2, 1);
  cap := case when rw->>'lc' ~ '^[0-9]+(\.[0-9]+)?$' then (rw->>'lc')::numeric else 50 end;
  cap := least(500, greatest(0, cap));
  -- баллы за прослушивание, с дневным пределом
  select coalesce(sum((e->>'v')::numeric), 0) into today
    from jsonb_array_elements(coalesce(g.data->'log', '[]'::jsonb)) e
   where e->>'s' = sid and e->>'k' = 'listen' and (e->>'d')::timestamptz > date_trunc('day', now() at time zone 'Europe/Samara') at time zone 'Europe/Samara';
  pts := least(per, greatest(0, cap - today));
  pts := round(round(pts * 2) / 2, 1);
  if pts > 0 then
    insert into student_activity as sa (group_id, student_id, day, lspts) values (g.id, sid, _today(), pts)
      on conflict (group_id, student_id, day) do update set lspts = sa.lspts + pts;
    select * into g from groups where id = g.id for update;
    select (e.ord - 1)::int into idx from jsonb_array_elements(g.data->'students') with ordinality as e(v, ord) where e.v->>'id' = sid limit 1;
    if idx is not null then
      st := g.data->'students'->idx; d := g.data;
      if d->'log' is null or jsonb_typeof(d->'log') <> 'array' then d := jsonb_set(d, '{log}', '[]'::jsonb); end if;
      st := st || jsonb_build_object('q', coalesce((st->>'q')::numeric, 0) + pts, 'xp', coalesce((st->>'xp')::numeric, 0) + pts);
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

-- 3) Пересчёт за 8 и 9 декабря 2026 для «Мухаммад М.» и «Абдульмалик Р.»:
--    обычное прослушивание = 0,5 балла, «Повторял за чтецом» = 1 балл (не больше 50 за день). Баллы в рейтинге, опыт, записи журнала и
--    суточный счётчик исправляются вместе. Если для ученика найдётся не один человек с таким началом имени — ничего не меняется.
do $$
declare
  pat text; ng int; names text; gid uuid; g groups; sid text; sname text; idx int; st jsonb; d jsonb; lg jsonb; entry jsonb;
  dy date; cnt int; had numeric; fixed numeric; ent int; nsum numeric; target numeric; deficit numeric; fin numeric; dday numeric; dall numeric;
begin
  foreach pat in array array['Мухаммад М%', 'Абдульмалик Р%'] loop
    select count(*), string_agg(gg.name || ' / ' || (x->>'name'), '; ') into ng, names
      from groups gg, jsonb_array_elements(coalesce(gg.data->'students', '[]'::jsonb)) x where x->>'name' ilike pat;
    if ng <> 1 then
      raise exception 'По шаблону «%» найдено учеников: % (%). Нужен ровно один — пересчёт не выполнен.', pat, ng, coalesce(names, 'никого');
    end if;
  end loop;
  foreach pat in array array['Мухаммад М%', 'Абдульмалик Р%'] loop
    select gg.id, x->>'id', x->>'name' into gid, sid, sname
      from groups gg, jsonb_array_elements(coalesce(gg.data->'students', '[]'::jsonb)) x where x->>'name' ilike pat;
    select * into g from groups where id = gid for update;
    d := g.data; lg := coalesce(d->'log', '[]'::jsonb); dall := 0;
    foreach dy in array array['2026-12-08', '2026-12-09']::date[] loop
      select count(*) into cnt from listens l
       where l.group_id = g.id and l.student_id = sid and (l.at at time zone 'Europe/Samara')::date = dy;
      select coalesce(sum((e->>'v')::numeric), 0) into had from jsonb_array_elements(lg) e
       where e->>'s' = sid and e->>'k' = 'listen' and ((e->>'d')::timestamptz at time zone 'Europe/Samara')::date = dy;
      select coalesce(sum((e->>'v')::numeric), 0) into fixed from jsonb_array_elements(lg) e
       where e->>'s' = sid and e->>'k' = 'listen' and e->>'fix' = 'true' and ((e->>'d')::timestamptz at time zone 'Europe/Samara')::date = dy;
      select count(*) into ent from jsonb_array_elements(lg) e
       where e->>'s' = sid and e->>'k' = 'listen' and coalesce(e->>'fix', '') <> 'true' and ((e->>'d')::timestamptz at time zone 'Europe/Samara')::date = dy;
      -- обычные записи дня → по 0,5
      -- обычное прослушивание → 0,5; запись «Повторял за чтецом» → 1
      select coalesce(sum(case when e->>'note' like '🎧 Повторял%' then 1 else 0.5 end), 0) into nsum from jsonb_array_elements(lg) e
       where e->>'s' = sid and e->>'k' = 'listen' and coalesce(e->>'fix', '') <> 'true' and ((e->>'d')::timestamptz at time zone 'Europe/Samara')::date = dy;
      select coalesce(jsonb_agg(case when e->>'s' = sid and e->>'k' = 'listen' and coalesce(e->>'fix', '') <> 'true'
                                      and ((e->>'d')::timestamptz at time zone 'Europe/Samara')::date = dy
                                     then jsonb_set(e, '{v}', (case when e->>'note' like '🎧 Повторял%' then '1' else '0.5' end)::jsonb) else e end order by o), '[]'::jsonb)
        into lg from jsonb_array_elements(lg) with ordinality as t(e, o);
      target := least(50, cnt * 0.5);
      deficit := target - nsum - fixed;           -- прослушивания, по которым записи не было (лимит и т. п.)
      if deficit > 0 then
        entry := jsonb_build_object('id', encode(extensions.gen_random_bytes(6), 'hex'), 's', sid, 't', 'q', 'v', deficit, 'k', 'listen', 'fix', true,
                  'g', encode(extensions.gen_random_bytes(6), 'hex'),
                  'note', '🎧 Пересчёт прослушиваний ' || to_char(dy, 'DD.MM') || ' (по 0,5 за каждое)',
                  'd', to_char(least(now(), (dy + time '20:00') at time zone 'Europe/Samara') at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
        lg := jsonb_build_array(entry) || lg;
      else deficit := 0;
      end if;
      fin := nsum + fixed + deficit;
      dday := fin - had; dall := dall + dday;
      insert into student_activity as sa (group_id, student_id, day, lspts) values (g.id, sid, dy, greatest(0, dday))
        on conflict (group_id, student_id, day) do update set lspts = greatest(0, sa.lspts + dday);
      raise notice '% · % · прослушиваний %, записей %, было % → стало % балла', sname, to_char(dy, 'DD.MM'), cnt, ent, had, fin;
    end loop;
    select (x.ord - 1)::int into idx from jsonb_array_elements(d->'students') with ordinality as x(v, ord) where x.v->>'id' = sid limit 1;
    st := d->'students'->idx;
    st := st || jsonb_build_object('q', greatest(0, coalesce((st->>'q')::numeric, 0) + dall), 'xp', greatest(0, coalesce((st->>'xp')::numeric, 0) + dall));
    d := jsonb_set(jsonb_set(d, '{log}', lg), array['students', idx::text], st);
    update groups set data = d, version = version + 1, updated_at = now() where id = g.id;
    raise notice '%: всего изменение баллов %, теперь «Коран» %', sname, dall, st->>'q';
  end loop;
end $$;

-- Проверка: записи за прослушивание у этих двух учеников
select g.name as группа, x->>'name' as ученик, e->>'note' as запись, e->>'v' as баллы, e->>'d' as когда
  from groups g, jsonb_array_elements(g.data->'students') x, jsonb_array_elements(g.data->'log') e
 where (x->>'name' ilike 'Мухаммад М%' or x->>'name' ilike 'Абдульмалик Р%')
   and e->>'s' = x->>'id' and e->>'k' = 'listen' and (e->>'d')::timestamptz > now() - interval '3 days'
 order by 2, 5 desc limit 60;
notify pgrst, 'reload schema';
