-- Доначислить Мухаммаду М. (группа «Мальчики 6-12 лет») баллы за прослушивания, которые не засчитались из-за лимита 10 в день.
-- Считает по таблице listens за последние 14 дней: за каждый день баллов должно быть не больше 30 и не больше числа прослушиваний,
-- сколько уже начислено — вычитает, разницу добавляет записью в журнал. Повторный запуск ничего не добавит.
-- Запускать ПОСЛЕ delta_listen_cap.sql.
do $$
declare g groups; sid text; idx int; st jsonb; d jsonb; r record; had int; miss int; entry jsonb; ng int; ns int; tot int := 0;
begin
  select count(*) into ng from groups where name ilike 'Мальчики%6%12%';
  if ng <> 1 then raise exception 'Нашлось групп «Мальчики 6-12»: %, нужна ровно одна', ng; end if;
  select * into g from groups where name ilike 'Мальчики%6%12%';
  select count(*) into ns from jsonb_array_elements(coalesce(g.data->'students', '[]'::jsonb)) e where e->>'name' ilike 'Мухаммад М%';
  if ns <> 1 then raise exception 'Нашлось учеников «Мухаммад М»: %, нужен ровно один', ns; end if;
  select e->>'id' into sid from jsonb_array_elements(g.data->'students') e where e->>'name' ilike 'Мухаммад М%';
  for r in
    select (l.at at time zone 'Europe/Samara')::date as day, count(*)::int as cnt
      from listens l where l.group_id = g.id and l.student_id = sid and l.at > now() - interval '14 days'
     group by 1 order by 1
  loop
    select * into g from groups where id = g.id for update;
    select coalesce(sum((e->>'v')::int), 0) into had
      from jsonb_array_elements(coalesce(g.data->'log', '[]'::jsonb)) e
     where e->>'s' = sid and e->>'k' = 'listen'
       and ((e->>'d')::timestamptz at time zone 'Europe/Samara')::date = r.day;
    miss := least(r.cnt, 30) - had;
    if miss > 0 then
      select (x.ord - 1)::int into idx from jsonb_array_elements(g.data->'students') with ordinality as x(v, ord) where x.v->>'id' = sid limit 1;
      st := g.data->'students'->idx; d := g.data;
      if d->'log' is null or jsonb_typeof(d->'log') <> 'array' then d := jsonb_set(d, '{log}', '[]'::jsonb); end if;
      st := st || jsonb_build_object('q', coalesce((st->>'q')::numeric, 0)::int + miss, 'xp', coalesce((st->>'xp')::numeric, 0)::int + miss);
      entry := jsonb_build_object('id', encode(extensions.gen_random_bytes(6), 'hex'), 's', sid, 't', 'q', 'v', miss, 'k', 'listen',
                                  'g', encode(extensions.gen_random_bytes(6), 'hex'),
                                  'note', '🎧 Доначислено за прослушивания (' || to_char(r.day, 'DD.MM') || ', лимит был 10 в день)',
                                  'd', to_char(((r.day + time '20:00') at time zone 'Europe/Samara') at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
      d := jsonb_set(jsonb_set(d, '{log}', jsonb_build_array(entry) || (d->'log')), array['students', idx::text], st);
      update groups set data = d, version = version + 1, updated_at = now() where id = g.id;
      tot := tot + miss;
    end if;
  end loop;
  raise notice 'Доначислено Мухаммаду М.: % баллов', tot;
end $$;

-- Проверка: что теперь в журнале у Мухаммада М.
select e->>'note' as запись, e->>'v' as баллы, e->>'d' as когда
  from groups g, jsonb_array_elements(g.data->'log') e
 where g.name ilike 'Мальчики%6%12%' and e->>'k' = 'listen'
   and e->>'s' = (select x->>'id' from jsonb_array_elements(g.data->'students') x where x->>'name' ilike 'Мухаммад М%' limit 1)
 order by e->>'d' desc limit 20;
