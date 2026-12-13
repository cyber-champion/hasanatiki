-- Use quarter-point listening and half-point repeat rates for all groups.
do $migration$
declare
  source text;
  original text;
  old_repeat constant text := $rate$(rew->>'lr')::numeric else 1 end$rate$;
  new_repeat constant text := $rate$(rew->>'lr')::numeric else 0.5 end$rate$;
  old_listen constant text := $rate$(rew->>'ls')::numeric else 0.5 end$rate$;
  new_listen constant text := $rate$(rew->>'ls')::numeric else 0.25 end$rate$;
begin
  original := pg_get_functiondef('public.listen_score(text,text,text,boolean)'::regprocedure);
  if (strpos(original, old_repeat) = 0 and strpos(original, new_repeat) = 0)
    or (strpos(original, old_listen) = 0 and strpos(original, new_listen) = 0) then
    raise exception 'listen_score source changed';
  end if;
  source := replace(replace(original, old_repeat, new_repeat), old_listen, new_listen);
  if source is distinct from original then execute source; end if;
end $migration$;

update public.groups g
   set data = jsonb_set(g.data, '{rew}',
     (case when jsonb_typeof(g.data->'rew') = 'object' then g.data->'rew' else '{}'::jsonb end) ||
     '{"ls":0.25,"lr":0.5,"rateStep":0.25}'::jsonb),
     version = g.version + 1,
     updated_at = now()
 where (g.data #> '{rew,ls}') is distinct from '0.25'::jsonb
    or (g.data #> '{rew,lr}') is distinct from '0.5'::jsonb
    or (g.data #> '{rew,rateStep}') is distinct from '0.25'::jsonb;
