-- Этап 2а большого обновления: сундук за каждый 8-й урок, жемчужины за уровни, суры и каждые 30 подтверждённых намазов.
-- Безопасно запускать повторно (столбцы и функции создаются, если их нет; патчи пропускаются, если уже применены).

alter table wallets add column if not exists lvl_paid  int not null default 1;
alter table wallets add column if not exists sur_paid  int not null default 0;
alter table wallets add column if not exists pray_paid int not null default 0;

-- Уровень по опыту. Пороги совпадают с массивом LV в index.html (1–30), дальше «Вечная легенда ★N» каждые 1500 опыта до уровня 100.
create or replace function _lvl_of(p_xp numeric) returns int language sql immutable as $$
  select case when coalesce(p_xp, 0) >= 6320 then least(100, 30 + floor((coalesce(p_xp, 0) - 6320) / 1500)::int)
    else (select count(*)::int from unnest(array[0,15,40,80,130,200,300,450,650,770,905,1055,1220,1400,1595,1805,2030,2270,2525,2795,3080,3380,3695,4025,4370,4730,5105,5495,5900]) t where coalesce(p_xp, 0) >= t) end
$$;

-- Жемчужины за прогресс: +1 за каждый новый уровень, +1 за каждую выученную суру, +1 за каждые 30 подтверждённых родителем намазов.
create or replace function _progress_pay(g uuid, sid text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare w wallets; st jsonb; lv int; ns int; tot int; npr int; dl int := 0; ds int := 0; dp int := 0;
begin
  select e.v into st from groups gr, jsonb_array_elements(gr.data->'students') e(v) where gr.id = g and e.v->>'id' = sid limit 1;
  if st is null then return '{}'::jsonb; end if;
  select * into w from wallets where group_id = g and student_id = sid for update;
  if not found then return '{}'::jsonb; end if;
  lv := _lvl_of(coalesce((st->>'xp')::numeric, 0));
  if lv > w.lvl_paid then dl := lv - w.lvl_paid; end if;
  ns := case when jsonb_typeof(st->'sur') = 'array' then jsonb_array_length(st->'sur') else 0 end;
  if ns > w.sur_paid then ds := ns - w.sur_paid; end if;
  select coalesce(sum(_bits(ok)), 0)::int into tot from prayer_log where group_id = g and student_id = sid;
  npr := tot / 30;
  if npr > w.pray_paid then dp := npr - w.pray_paid; end if;
  if dl + ds + dp > 0 then
    update wallets set pearls = pearls + dl + ds + dp, lvl_paid = greatest(lvl_paid, lv), sur_paid = greatest(sur_paid, ns),
           pray_paid = greatest(pray_paid, npr), updated_at = now() where group_id = g and student_id = sid;
    if dl > 0 then insert into wallet_log (group_id, student_id, kind, dates, pearls, note) values (g, sid, 'level', 0, dl, 'новый уровень ' || lv); end if;
    if ds > 0 then insert into wallet_log (group_id, student_id, kind, dates, pearls, note) values (g, sid, 'surah', 0, ds, 'выученная сура'); end if;
    if dp > 0 then insert into wallet_log (group_id, student_id, kind, dates, pearls, note) values (g, sid, 'pray30', 0, dp, '30 подтверждённых намазов'); end if;
  end if;
  return jsonb_build_object('lvl', dl, 'sur', ds, 'pray', dp, 'prayn', tot, 'level', lv);
end $$;
revoke all on function _lvl_of(numeric), _progress_pay(uuid, text) from public, anon, authenticated;

-- Патчи живых функций (текст берётся из базы, поэтому чужие правки не затираются)
do $x$
declare d text;
begin
  -- 1. wallet_get: считает жемчужины за прогресс и возвращает ppay
  select pg_get_functiondef('public.wallet_get(text,text)'::regprocedure) into d;
  if d not like '%_progress_pay%' then
    d := replace(d, 'mc := _mosque_credit(s.group_id, s.student_id);', 'mc := _mosque_credit(s.group_id, s.student_id); pp := _progress_pay(s.group_id, s.student_id);');
    d := replace(d, 'w wallets; t json; mc int;', 'w wallets; t json; mc int; pp jsonb;');
    d := replace(d, '''mcredit'', mc)', '''mcredit'', mc, ''ppay'', pp)');
    if d not like '%_progress_pay%' or d not like '%pp jsonb%' or d not like '%ppay%' then raise exception 'patch_failed wallet_get'; end if;
    execute d;
  end if;
  -- 2. сундук за каждый 8-й урок со звездой (было 3-й)
  select pg_get_functiondef('public._wallet_lesson(uuid,text,integer,integer,integer)'::regprocedure) into d;
  if d like '%lessons % 3 = 0 then ch := 1%' then
    d := replace(d, 'lessons % 3 = 0 then ch := 1', 'lessons % 8 = 0 then ch := 1');
    if d like '%lessons % 3 = 0 then ch := 1%' then raise exception 'patch_failed lesson'; end if;
    execute d;
  end if;
  -- 3. финики из сундука входят в дневной счётчик фиников (лимит уроков 80 в день)
  select pg_get_functiondef('public.chest_pick(text,text,integer)'::regprocedure) into d;
  if d not like '%day_dates%' then
    d := replace(d, 'earned = earned + (x->>''n'')::int where', 'earned = earned + (x->>''n'')::int, day_dates = case when day = _today() then day_dates + (x->>''n'')::int else day_dates end where');
    if d not like '%day_dates%' then raise exception 'patch_failed chest'; end if;
    execute d;
  end if;
end $x$;
