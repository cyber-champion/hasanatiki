-- «Мой город»: доход города настраивается из кабинета учителя (⚙️ Ещё → 💰 Начисления, groups.data->'rew'):
-- cd — сколько зданий дают 1 финик в день (0 = город не приносит), cm — потолок фиников в день. По умолчанию 3,5 и 10.
-- Патч функции дохода; повторный запуск остановится на «already».
create or replace function public._oasis_city_rate(p_data jsonb, p_n bigint) returns numeric
language sql immutable as $f$
  select case when coalesce((p_data->'rew'->>'cd')::numeric,3.5) <= 0 then 0
         else least(coalesce((p_data->'rew'->>'cm')::numeric,10), p_n/coalesce((p_data->'rew'->>'cd')::numeric,3.5)) end
$f$;

do $x$
declare d text;
begin
  d := pg_get_functiondef('public.oasis_city(text,text,text,text,integer)'::regprocedure);
  if position('_oasis_city_rate' in d) > 0 then raise exception 'already'; end if;
  if position($q$inc_rate := least(10, inc_n/3.5);$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$inc_rate := least(10, inc_n/3.5);$q$, $q$inc_rate := _oasis_city_rate(g.data, inc_n);$q$);
  if position($q$least(10,(select count(*) from jsonb_object_keys(coalesce(c.plots,'{}'::jsonb)))/3.5)$q$ in d)=0 then raise exception 'patch_failed'; end if;
  d := replace(d, $q$least(10,(select count(*) from jsonb_object_keys(coalesce(c.plots,'{}'::jsonb)))/3.5)$q$, $q$_oasis_city_rate(g.data,(select count(*) from jsonb_object_keys(coalesce(c.plots,'{}'::jsonb))))$q$);
  execute d;
end $x$;

notify pgrst, 'reload schema';
