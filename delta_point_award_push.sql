-- Личные push-уведомления о новых баллах, начисленных учителем.
create function public._push_point_awards() returns trigger
language plpgsql set search_path = public, pg_temp as $$
begin
  if new.data->'log' is not distinct from old.data->'log'
     or jsonb_typeof(new.data->'log') is distinct from 'array'
     or jsonb_typeof(new.data->'students') is distinct from 'array'
     or not exists (select 1 from push_config) then return new; end if;

  with previous as (
    select e->>'id' as id
      from jsonb_array_elements(case when jsonb_typeof(old.data->'log') = 'array'
                                    then old.data->'log' else '[]'::jsonb end) e
  ), entries as (
    select distinct on (e->>'id') e->>'s' as student_id,
           case when e->>'v' ~ '^[1-9][0-9]{0,8}$' then (e->>'v')::integer end as points
      from jsonb_array_elements(new.data->'log') e
     where e->'award' = 'true'::jsonb
       and e->>'t' in ('n', 'q', 'x') and nullif(e->>'id', '') is not null
       and not exists (select 1 from previous p where p.id = e->>'id')
     order by e->>'id'
  ), awards as (
    select student_id, sum(points) as points
      from entries
     where points > 0
     group by student_id
  )
  insert into push_queue (group_id, student_id, title, body, url)
  select new.id, a.student_id, '⭐ Новые баллы',
         'Учитель начислил +' || a.points, '#/g/' || new.slug || '/rating'
    from awards a
   where exists (select 1 from jsonb_array_elements(new.data->'students') s
                 where s->>'id' = a.student_id and s->>'hid' is distinct from 'true');

  return new;
end $$;

revoke all on function public._push_point_awards() from public, anon, authenticated;
create trigger push_point_awards after update of data on public.groups
for each row execute function public._push_point_awards();
