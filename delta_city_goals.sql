-- «Мой город»: награды за цели (+5 фиников, один раз) и улучшение зданий до уровня 2 (за цену постройки).
-- Дом +2 жителя, многоэтажка +6, остальные здания дают +50% работы или радости. Патч живой функции, повторный запуск остановится на 'already'.
alter table public.oasis_cities add column if not exists goals text[] not null default '{}';
alter table public.oasis_cities add column if not exists levels jsonb not null default '{}'::jsonb;

do $x$
declare d text;
begin
  d := pg_get_functiondef('public.oasis_city(text,text,text,text,integer)'::regprocedure);
  if position('''upgrade''' in d) > 0 then raise exception 'already'; end if;
  if position($q$market jsonb; catalog jsonb; map jsonb; residents integer;$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$market jsonb; catalog jsonb; map jsonb; residents integer;$q$, $q$market jsonb; catalog jsonb; map jsonb; residents integer; st record;$q$);
  if position($q$p_action not in ('view','build','pave','move'$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$p_action not in ('view','build','pave','move'$q$, $q$p_action not in ('view','build','pave','claim','upgrade','move'$q$);
  if position($q$if p_action in ('build','pave','harvest') then$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$if p_action in ('build','pave','harvest') then$q$, $q$if p_action in ('build','pave','claim','upgrade','harvest') then$q$);
  if position($q$    when 'move' then$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$    when 'move' then$q$, $q$    when 'claim' then
      if p_code is null or p_code not in ('first','paved','mosque','water','work','joy','green','knowledge','pop20') then raise exception 'bad_input'; end if;
      if p_code = any(c.goals) then raise exception 'city_claimed'; end if;
      select coalesce(sum(case when v='house' then 4+(case when c.levels->>k='2' then 2 else 0 end) when v='tower' then 12+(case when c.levels->>k='2' then 6 else 0 end) else 0 end),0)::integer as cap,
             count(*) filter (where v='well')*12 as wat,
             coalesce(sum(ceil((case v when 'bakery' then 6 when 'garden' then 6 when 'market' then 8 when 'workshop' then 10 when 'school' then 6 when 'clinic' then 6 when 'mosque' then 3 when 'library' then 3 when 'madrasa' then 5 when 'university' then 8 when 'bathhouse' then 3 else 0 end)*(case when c.levels->>k='2' then 1.5 else 1 end))),0)::integer as jobs,
             coalesce(sum(ceil((case v when 'park' then 3 when 'flowers' then 1 when 'palms' then 2 when 'fountain' then 3 when 'bathhouse' then 3 when 'mosque' then 2 when 'library' then 2 when 'madrasa' then 1 else 0 end)*(case when c.levels->>k='2' then 1.5 else 1 end))),0)::integer as joy,
             count(*) filter (where v='mosque') as mq, count(*) filter (where v='park') as pk,
             count(*) filter (where v='flowers') as fl, count(*) filter (where v='palms') as pl,
             count(*) filter (where v='school') as sc, count(*) filter (where v='library') as lb,
             count(*) filter (where v='madrasa') as md
        into st from jsonb_each_text(c.plots) as plot(k,v);
      n := least(st.cap,st.wat);
      if not (case p_code
        when 'first' then n>=4 when 'paved' then c.paved when 'mosque' then st.mq>0
        when 'water' then st.cap>0 and st.wat>=st.cap
        when 'work' then n>0 and st.jobs>=ceil(n/2.0)
        when 'joy' then n>0 and st.joy>=ceil(n/3.0)
        when 'green' then st.pk>0 and st.fl>0 and st.pl>0
        when 'knowledge' then st.sc>0 and st.lb>0 and st.md>0
        else n>=20 end) then raise exception 'city_goal'; end if;
      update wallets set dates=dates+5, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_goal',5,0,p_code);
      c.goals := c.goals || array[p_code];
    when 'upgrade' then
      if p_slot is null or p_slot not between 0 and 35 or not (c.plots ? p_slot::text) then raise exception 'bad_input'; end if;
      if c.levels->>(p_slot::text) = '2' then raise exception 'city_maxed'; end if;
      select * into building from _oasis_city_catalog() where code=c.plots->>(p_slot::text);
      if w.dates < building.cost then raise exception 'poor'; end if;
      update wallets set dates=dates-building.cost, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_build',-building.cost,0,'upgrade:'||building.code);
      c.levels := c.levels || jsonb_build_object(p_slot::text,'2');
    when 'move' then$q$);
  if position($q$      c.plots := (c.plots - p_slot::text) || jsonb_build_object((p_code::integer)::text, c.plots->>(p_slot::text));$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$      c.plots := (c.plots - p_slot::text) || jsonb_build_object((p_code::integer)::text, c.plots->>(p_slot::text));$q$, $q$      c.levels := case when c.levels ? p_slot::text then (c.levels - p_slot::text) || jsonb_build_object((p_code::integer)::text, c.levels->>(p_slot::text)) else c.levels end;
      c.plots := (c.plots - p_slot::text) || jsonb_build_object((p_code::integer)::text, c.plots->>(p_slot::text));$q$);
  if position($q$      c.plots := c.plots - p_slot::text;$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$      c.plots := c.plots - p_slot::text;$q$, $q$      c.levels := c.levels - p_slot::text;
      c.plots := c.plots - p_slot::text;$q$);
  if position($q$update oasis_cities set plots=c.plots,paved=c.paved,$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$update oasis_cities set plots=c.plots,paved=c.paved,$q$, $q$update oasis_cities set plots=c.plots,goals=c.goals,levels=c.levels,paved=c.paved,$q$);
  if position($q$  select least(
    coalesce(sum(case v when 'house' then 4 when 'tower' then 12 else 0 end),0),
    count(*) filter (where v='well')*12) into residents from jsonb_each_text(map) as plot(k,v);$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$  select least(
    coalesce(sum(case v when 'house' then 4 when 'tower' then 12 else 0 end),0),
    count(*) filter (where v='well')*12) into residents from jsonb_each_text(map) as plot(k,v);$q$, $q$  select least(
    coalesce(sum(case when v='house' then 4+(case when c.levels->>k='2' then 2 else 0 end) when v='tower' then 12+(case when c.levels->>k='2' then 6 else 0 end) else 0 end),0),
    count(*) filter (where v='well')*12) into residents from jsonb_each_text(map) as plot(k,v);$q$);
  if position($q$'paved',coalesce(c.paved,false),'market',market);$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$'paved',coalesce(c.paved,false),'market',market);$q$, $q$'paved',coalesce(c.paved,false),'levels',coalesce(c.levels,'{}'::jsonb),'goals',to_jsonb(coalesce(c.goals,'{}'::text[])),'market',market);$q$);
  execute d;
  d := pg_get_functiondef('public.oasis_city_peek(text,text,text,text,text)'::regprocedure);
  d := replace(d, $q$'paved', coalesce(c.paved, false));$q$, $q$'paved', coalesce(c.paved, false), 'levels', coalesce(c.levels, '{}'::jsonb));$q$);
  if position('levels' in d)=0 then raise exception 'peek_failed'; end if;
  execute d;
end $x$;

notify pgrst, 'reload schema';
