-- Стадион в «Моём городе»: цена 30, открывается после 7 уроков; 12 рабочих мест и 6 радости.
-- Безопасно запускать повторно.
do $x$
declare d text; r text;
begin
  d := pg_get_functiondef('public._oasis_city_catalog()'::regprocedure);
  if position('stadium' in d) = 0 then
    r := replace(d, '(''university'',24,6)', '(''university'',24,6), (''stadium'',30,7)');
    if position('stadium' in r) = 0 then raise exception 'patch_failed catalog'; end if;
    execute r;
  end if;
  d := pg_get_functiondef('public.oasis_city(text,text,text,text,integer)'::regprocedure);
  if position('stadium' in d) = 0 then
    r := replace(d, 'when ''bathhouse'' then 3 else 0 end', 'when ''bathhouse'' then 3 when ''stadium'' then 12 else 0 end');
    r := replace(r, 'when ''madrasa'' then 1 else 0 end', 'when ''madrasa'' then 1 when ''stadium'' then 6 else 0 end');
    if (length(r) - length(replace(r, 'stadium', ''))) / 7 <> 2 then raise exception 'patch_failed city count'; end if;
    execute r;
  end if;
end $x$;
