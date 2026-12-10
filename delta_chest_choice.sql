-- Сундук: настоящий выбор из трёх РАЗНЫХ подарков (вещь / финики / жемчужина), а не «20, 30 или 40 фиников».
-- Вещь — любая ещё не купленная за финики (сначала дешёвые до 70, потом до 150), финики по цене вещи (~70%), жемчужина — 1.
-- Если вещей не осталось: финики / жемчужина / ещё один сундук (k='c'). Порядок карточек случайный.
-- Безопасно запускать повторно.
create or replace function chest_open(p_slug text, p_stoken text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare s student_sessions; w wallets; o jsonb; it text; pr int := 0; dn int; ids text[]; ord jsonb := '[]'; i int; a jsonb[];
begin
  s := _wauth(p_slug, p_stoken); w := _wallet(s.group_id, s.student_id);
  if w.offer is not null then return _wjson(w); end if;
  if w.chests < 1 then raise exception 'no_chest'; end if;
  ids := array['h_tub','h_tub2','h_kuf','sc_red','sc_grn','sc_str','bl_tur','bl_blu','bl_grn','t_rug','t_pil','t_lamp','t_shelf','t_rehal','t_palm','t_jug',
    'h_ruby','sc_ora','sc_pur','bl_pur','t_globe','t_tea','t_clock','t_quill'];
  select x, (select price from _shop(x)) into it, pr from unnest(ids) x
   where not (w.items ? x) and (select price from _shop(x)) <= 70 order by random() limit 1;
  if it is null then
    select x, (select price from _shop(x)) into it, pr from unnest(ids) x
     where not (w.items ? x) and (select price from _shop(x)) <= 150 order by random() limit 1;
  end if;
  if it is not null then
    dn := greatest(25, least(100, 5 * round(pr * 0.7 / 5.0)::int));
    a := array[jsonb_build_object('k','i','id',it), jsonb_build_object('k','d','n',dn), jsonb_build_object('k','p','n', case when pr >= 100 then 2 else 1 end)];
  else
    a := array[jsonb_build_object('k','d','n',30), jsonb_build_object('k','p','n',1), jsonb_build_object('k','c','n',1)];
  end if;
  o := '[]'::jsonb;
  for i in select g from generate_series(1,3) g order by random() loop o := o || a[i]; end loop;
  update wallets set chests = chests - 1, offer = o, updated_at = now() where group_id = s.group_id and student_id = s.student_id returning * into w;
  return _wjson(w);
end $$;

create or replace function chest_pick(p_slug text, p_stoken text, p_idx int) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare s student_sessions; w wallets; x jsonb;
begin
  s := _wauth(p_slug, p_stoken); w := _wallet(s.group_id, s.student_id);
  if w.offer is null then raise exception 'no_offer'; end if;
  if p_idx is null or p_idx < 0 or p_idx > 2 then raise exception 'bad_input'; end if;
  x := w.offer->p_idx;
  if x->>'k' = 'd' then update wallets set dates = dates + (x->>'n')::int, earned = earned + (x->>'n')::int,
      day_dates = case when day = _today() then day_dates + (x->>'n')::int else day_dates end where group_id = s.group_id and student_id = s.student_id;
  elsif x->>'k' = 'p' then update wallets set pearls = pearls + (x->>'n')::int where group_id = s.group_id and student_id = s.student_id;
  elsif x->>'k' = 'c' then update wallets set chests = chests + 1 where group_id = s.group_id and student_id = s.student_id;
  elsif x->>'k' = 'i' and not (w.items ? (x->>'id')) then update wallets set items = items || jsonb_build_array(x->>'id') where group_id = s.group_id and student_id = s.student_id;
  end if;
  update wallets set offer = null, updated_at = now() where group_id = s.group_id and student_id = s.student_id returning * into w;
  insert into wallet_log (group_id, student_id, kind, dates, pearls, note)
    values (s.group_id, s.student_id, 'chest', case when x->>'k' = 'd' then (x->>'n')::int else 0 end, case when x->>'k' = 'p' then (x->>'n')::int else 0 end, coalesce(x->>'id', x->>'k'));
  return _wjson(w);
end $$;

revoke all on function chest_open(text, text), chest_pick(text, text, int) from public;
grant execute on function chest_open(text, text), chest_pick(text, text, int) to anon, authenticated;
