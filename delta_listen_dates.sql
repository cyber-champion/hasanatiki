-- One date per five eligible plays, separate from the existing point rates.
do $listen_dates$
declare
  source text := pg_get_functiondef('public.listen_score(text,text,text,boolean)'::regprocedure);
  old_return constant text := '  return json_build_object(''ok'', true, ''total'', sura_total, ''points'', points);';
  new_return constant text := $award$  -- Play and repeat share a counter across days and linked groups.
  select count(*) > 0 and count(*) % 5 = 0 into date_due from listens
   where group_id in (g.id, peer) and student_id = sid
     and at >= timestamptz '2026-12-15 04:22:18+00';
  if date_due then
    perform _wallet(g.id, sid);
    update wallets set dates = dates + 1, earned = earned + 1, updated_at = now()
     where group_id = g.id and student_id = sid;
    insert into wallet_log(group_id, student_id, kind, dates, pearls)
      values (g.id, sid, 'listen_bonus', 1, 0);
  end if;
  return json_build_object('ok', true, 'total', sura_total, 'points', points,
                           'dates', case when date_due then 1 else 0 end);$award$;
begin
  if strpos(source, new_return)>0 then return; end if;
  if strpos(source, old_return)=0 or strpos(source,'  wallet_rounding_delta int;')=0 then
    raise exception 'listen_score dates source changed';
  end if;
  source := replace(source,'  wallet_rounding_delta int;',E'  wallet_rounding_delta int;\n  date_due boolean;');
  execute replace(source,old_return,new_return);
end $listen_dates$;
