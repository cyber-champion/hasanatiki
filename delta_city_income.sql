-- «Мой город»: город понемногу приносит финики. Каждые ~3,5 здания дают 1 финик в день (не больше 10 в день),
-- копится до 2 суток, ученик забирает кнопкой «Собрать». Патч живой функции, повторный запуск остановится на «already».
alter table public.oasis_cities add column if not exists income_at timestamptz not null default now();

do $x$
declare d text;
begin
  d := pg_get_functiondef('public.oasis_city(text,text,text,text,integer)'::regprocedure);
  if position('''income''' in d) > 0 then raise exception 'already'; end if;
  if position($q$market jsonb; catalog jsonb; map jsonb; residents integer; st record;$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$market jsonb; catalog jsonb; map jsonb; residents integer; st record;$q$, $q$market jsonb; catalog jsonb; map jsonb; residents integer; st record; inc_n integer; inc_rate numeric; inc_pend integer;$q$);
  if position($q$p_action not in ('view','build','pave','claim','upgrade','move'$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$p_action not in ('view','build','pave','claim','upgrade','move'$q$, $q$p_action not in ('view','build','pave','claim','upgrade','income','move'$q$);
  if position($q$if p_action in ('build','pave','claim','upgrade','harvest') then$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$if p_action in ('build','pave','claim','upgrade','harvest') then$q$, $q$if p_action in ('build','pave','claim','upgrade','income','harvest') then$q$);
  if position($q$    when 'move' then$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$    when 'move' then$q$, $q$    when 'income' then
      select count(*) into inc_n from jsonb_object_keys(c.plots);
      inc_rate := least(10, inc_n/3.5);
      inc_pend := floor(inc_rate*least(extract(epoch from now()-c.income_at)::numeric/86400.0,2))::integer;
      if inc_pend < 1 then raise exception 'city_income_wait'; end if;
      update wallets set dates=dates+inc_pend, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_income',inc_pend,0,'city');
      c.income_at := case when now()-c.income_at >= interval '2 days' then now()
                          else c.income_at + interval '1 day' * (inc_pend/inc_rate)::double precision end;
    when 'move' then$q$);
  if position($q$update oasis_cities set plots=c.plots,goals=c.goals,levels=c.levels,paved=c.paved,$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$update oasis_cities set plots=c.plots,goals=c.goals,levels=c.levels,paved=c.paved,$q$, $q$update oasis_cities set plots=c.plots,goals=c.goals,levels=c.levels,income_at=c.income_at,paved=c.paved,$q$);
  if position($q$'goals',to_jsonb(coalesce(c.goals,'{}'::text[])),'market',market);$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$'goals',to_jsonb(coalesce(c.goals,'{}'::text[])),'market',market);$q$, $q$'goals',to_jsonb(coalesce(c.goals,'{}'::text[])),
    'income',coalesce(floor(least(10,(select count(*) from jsonb_object_keys(coalesce(c.plots,'{}'::jsonb)))/3.5)*least(extract(epoch from now()-c.income_at)::numeric/86400.0,2))::integer,0),
    'income_rate',round(least(10,(select count(*) from jsonb_object_keys(coalesce(c.plots,'{}'::jsonb)))/3.5),1),'market',market);$q$);
  execute d;
end $x$;

notify pgrst, 'reload schema';
