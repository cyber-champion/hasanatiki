-- Repeats and ordinary listening keep independent rates after the shared daily threshold.
do $listen_rates$
declare
  source text := pg_get_functiondef('public.listen_score(text,text,text,boolean)'::regprocedure);
  before_rate constant text := $rate$lower_rate := case when rew->>'la' ~ '^[0-9]+([.][0-9]+)?$'
                    then round(least(10, (rew->>'la')::numeric) * 4) / 4 else 0.25 end;$rate$;
  after_rate constant text := $rate$rate_key := case when coalesce(p_rep,false) then 'lar' else 'la' end;
  lower_rate := case when rew->>rate_key ~ '^[0-9]+([.][0-9]+)?$'
                    then round(least(10, (rew->>rate_key)::numeric) * 4) / 4
                    when rate_key='lar' then 0.5 else 0.25 end;$rate$;
begin
  if strpos(source,after_rate)>0 then return; end if;
  if strpos(source,before_rate)=0 or strpos(source,'  lower_rate numeric;')=0 then raise exception 'listen_score rate source changed'; end if;
  source := replace(source,'  lower_rate numeric;', E'  lower_rate numeric;\n  rate_key text;');
  execute replace(source,before_rate,after_rate);
end $listen_rates$;

-- A tab opened before the new field existed may still save other group settings.
do $save_rates$
declare
  source text := pg_get_functiondef('public.group_save(text,text,jsonb,int)'::regprocedure);
  before_update constant text := '  update groups set data = p_data, version = version + 1';
  keep_repeat_rate constant text := $guard$  if g.data #> '{rew,lar}' is not null and p_data #> '{rew,lar}' is null then
    p_data := jsonb_set(p_data,'{rew}',(case when jsonb_typeof(p_data->'rew')='object' then p_data->'rew' else g.data->'rew' end)
                                     || jsonb_build_object('lar',g.data #> '{rew,lar}'));
  end if;
$guard$;
begin
  if strpos(source,keep_repeat_rate)>0 then return; end if;
  if strpos(source,before_update)=0 then raise exception 'group_save source changed'; end if;
  execute replace(source,before_update,keep_repeat_rate||before_update);
end $save_rates$;
