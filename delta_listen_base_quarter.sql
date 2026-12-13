-- Let both ordinary listening rates use the same quarter-point step as the rate after the threshold.
do $migration$
declare
  source text;
  old_rounding constant text := 'normal_rate := round(least(10, normal_rate) * 2) / 2;';
  quarter_rounding constant text := 'normal_rate := round(least(10, normal_rate) * 4) / 4;';
  save_anchor constant text := '  update groups set data = p_data, version = version + 1, updated_at = now(), updated_by = t.id';
begin
  source := pg_get_functiondef('public.listen_score(text,text,text,boolean)'::regprocedure);
  if strpos(source, quarter_rounding) = 0 then
    if strpos(source, old_rounding) = 0 then raise exception 'listen_score source changed'; end if;
    execute replace(source, old_rounding, quarter_rounding);
  end if;

  source := pg_get_functiondef('public.group_save(text,text,jsonb,integer)'::regprocedure);
  if strpos(source, '{rew,rateStep}') = 0 then
    if strpos(source, save_anchor) = 0 then raise exception 'group_save source changed'; end if;
    execute replace(source, save_anchor, $guard$
  -- Older clients round both ordinary listening rates to half points on load.
  if p_data #> '{rew,rateStep}' is distinct from '0.25'::jsonb and exists (
    select 1 from jsonb_each(case when jsonb_typeof(g.data->'rew') = 'object'
                                 then g.data->'rew' else '{}'::jsonb end) rate
     where rate.key in ('ls','lr') and case when jsonb_typeof(rate.value) = 'number'
                    then mod((rate.value #>> '{}')::numeric, 0.5) <> 0 else false end
  ) then
    raise exception 'refresh_listen_points';
  end if;
$guard$ || save_anchor);
  end if;
end $migration$;
