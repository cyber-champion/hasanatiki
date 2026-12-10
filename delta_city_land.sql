-- Этап 2в: расширение острова (6→8→10→12 клеток в ряд) и новые здания эпох.
-- Расширение: 1→100 фиников и 12 жителей, 2→300 и 40, 3→800 и 90. Здания переезжают к центру нового поля.
-- Новые здания: небоскрёб (жильё 40, цена 70, 8 уроков), завод (24 места, 45, 8), вокзал (14 мест + 4 радости, 50, 9),
-- электростанция (20 мест, 55, 10), аэропорт (30 мест + 6 радости, 90, 12).
-- Безопасно запускать повторно.
alter table oasis_cities add column if not exists land int not null default 0;
do $x$ begin
  if not exists (select 1 from pg_constraint where conrelid='public.oasis_cities'::regclass and conname='oasis_cities_land_check') then
    alter table oasis_cities add constraint oasis_cities_land_check check (land between 0 and 3);
  end if;
end $x$;

create or replace function _city_n(l int) returns int language sql immutable as $$
  select (array[6,8,10,12])[least(3,greatest(0,coalesce(l,0)))+1] $$;
create or replace function _city_land_cost(l int) returns int language sql immutable as $$
  select (array[100,300,800])[least(2,greatest(0,coalesce(l,0)))+1] $$;
create or replace function _city_land_pop(l int) returns int language sql immutable as $$
  select (array[12,40,90])[least(2,greatest(0,coalesce(l,0)))+1] $$;
revoke all on function _city_n(int), _city_land_cost(int), _city_land_pop(int) from public, anon, authenticated;

create or replace function _cl_cap(p_code text, l int) returns int language sql immutable as $$
  select case p_code when 'house' then (array[4,6,9,13,18])[least(5,greatest(1,l))]
                     when 'tower' then (array[12,18,27,40,56])[least(5,greatest(1,l))]
                     when 'skyscraper' then (array[40,60,90,130,180])[least(5,greatest(1,l))] else 0 end $$;

do $x$
declare d text; r text;
begin
  d := pg_get_functiondef('public._oasis_city_catalog()'::regprocedure);
  if position('skyscraper' in d) = 0 then
    r := replace(d, '(''stadium'',30,7)', '(''stadium'',30,7), (''factory'',45,8), (''skyscraper'',70,8), (''station'',50,9), (''power'',55,10), (''airport'',90,12)');
    if position('skyscraper' in r) = 0 then raise exception 'patch_failed catalog'; end if;
    execute r;
  end if;

  d := pg_get_functiondef('public.oasis_city(text,text,text,text,integer)'::regprocedure);
  if position('''expand''' in d) = 0 then
    r := d;
    r := replace(r, 'p_slot not between 0 and 35', 'p_slot not between 0 and (_city_n(coalesce(c.land,0))*_city_n(coalesce(c.land,0))-1)');
    r := replace(r, 'p_code::integer not between 0 and 35', 'p_code::integer not between 0 and (_city_n(coalesce(c.land,0))*_city_n(coalesce(c.land,0))-1)');
    r := replace(r, '''trade'',''meal'')', '''trade'',''meal'',''expand'')');
    r := replace(r, '''upgrade'',''income'',''harvest'')', '''upgrade'',''income'',''harvest'',''expand'')');
    r := replace(r, 'when ''stadium'' then 12 else 0 end', 'when ''stadium'' then 12 when ''factory'' then 24 when ''station'' then 14 when ''power'' then 20 when ''airport'' then 30 else 0 end');
    r := replace(r, 'when ''stadium'' then 6 else 0 end', 'when ''stadium'' then 6 when ''station'' then 4 when ''airport'' then 6 else 0 end');
    r := replace(r, 'lesson_cursor=c.lesson_cursor,offering=c.offering,meals=c.meals', 'lesson_cursor=c.lesson_cursor,offering=c.offering,meals=c.meals,land=coalesce(c.land,0)');
    r := replace(r, '''upcost'',upcost,''goals''', '''upcost'',upcost,''land'',coalesce(c.land,0),''land_next'',case when coalesce(c.land,0)<3 then jsonb_build_object(''cost'',_city_land_cost(c.land),''pop'',_city_land_pop(c.land),''n'',_city_n(coalesce(c.land,0)+1)) end,''goals''');
    r := replace(r, E'    when ''income'' then\n', E'    when ''expand'' then
      if coalesce(c.land,0) >= 3 then raise exception ''city_maxed''; end if;
      if _city_pop(c.plots,c.levels) < _city_land_pop(c.land) then raise exception ''city_pop''; end if;
      cost_now := _city_land_cost(c.land);
      if w.dates < cost_now then raise exception ''poor''; end if;
      update wallets set dates=dates-cost_now, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,''city_build'',-cost_now,0,''land:''||(c.land+1));
      n := _city_n(c.land);
      cur_lv := (_city_n(c.land+1)-n)/2;
      c.plots := coalesce((select jsonb_object_agg((((k::int/n)+cur_lv)*_city_n(c.land+1)+(k::int%n)+cur_lv)::text, v) from jsonb_each_text(c.plots) as t(k,v)),''{}''::jsonb);
      c.levels := coalesce((select jsonb_object_agg((((k::int/n)+cur_lv)*_city_n(c.land+1)+(k::int%n)+cur_lv)::text, v) from jsonb_each_text(c.levels) as t(k,v)),''{}''::jsonb);
      c.land := c.land+1;
    when ''income'' then\n');
    if position('''expand'' then' in r) = 0 or position('_city_n(coalesce(c.land,0))*' in r) = 0
       or position('land=coalesce(c.land,0)' in r) = 0 or position('''land_next''' in r) = 0
       or position('''factory'' then 24' in r) = 0 or position('''station'' then 4' in r) = 0
       or position('''meal'',''expand''' in r) = 0 or position('''harvest'',''expand''' in r) = 0 then
      raise exception 'patch_failed city land';
    end if;
    execute r;
  end if;

  d := pg_get_functiondef('public.oasis_city_peek(text,text,text,text,text)'::regprocedure);
  if position('''land''' in d) = 0 then
    r := replace(d, '''levels'', coalesce(c.levels, ''{}''::jsonb))', '''levels'', coalesce(c.levels, ''{}''::jsonb), ''land'', coalesce(c.land, 0))');
    if position('''land''' in r) = 0 then raise exception 'patch_failed peek'; end if;
    execute r;
  end if;
end $x$;
notify pgrst, 'reload schema';
