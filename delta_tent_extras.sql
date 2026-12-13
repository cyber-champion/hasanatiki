-- Expanded tent inventory is enabled unless the group's teacher switches it off.
create or replace function public._tent_item_enabled(p_data jsonb, p_item text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p_data->'tentExtras', 'true'::jsonb) <> 'false'::jsonb
         or p_item not in ('t_globe','t_tea','t_clock','t_quill','t_map','t_bird','t_scope',
                           't_pot','t_kaaba','t_moon','t_fount','t_cup','t_big')
$$;

revoke all on function public._tent_item_enabled(jsonb, text) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.shop_buy(p_slug text, p_stoken text, p_item text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare s student_sessions; w wallets; c record;
begin
  s := _wauth(p_slug, p_stoken); w := _wallet(s.group_id, s.student_id);
  select * into c from _shop(p_item);
  if not found then raise exception 'bad_item'; end if;
  if w.items ? p_item then raise exception 'owned'; end if;
  if not _tent_item_enabled((select data from groups where id = s.group_id), p_item) then
    raise exception 'tent_extra_off';
  end if;
  if c.cur = 'd' and w.dates < c.price or c.cur = 'p' and w.pearls < c.price then raise exception 'poor'; end if;
  update wallets set dates = dates - case when c.cur = 'd' then c.price else 0 end,
                     pearls = pearls - case when c.cur = 'p' then c.price else 0 end,
                     items = items || jsonb_build_array(p_item),
                     equip = case when c.slot in ('hat','sc','bl') then equip || jsonb_build_object(c.slot, p_item) else equip end,
                     updated_at = now()
   where group_id = s.group_id and student_id = s.student_id returning * into w;
  insert into wallet_log (group_id, student_id, kind, dates, pearls, note)
    values (s.group_id, s.student_id, 'buy', case when c.cur = 'd' then -c.price else 0 end, case when c.cur = 'p' then -c.price else 0 end, p_item);
  return _wjson(w);
end $function$;

CREATE OR REPLACE FUNCTION public.chest_open(p_slug text, p_stoken text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare s student_sessions; w wallets; o jsonb; it text; pr int := 0; dn int; ids text[]; i int; a jsonb[]; group_data jsonb;
begin
  s := _wauth(p_slug, p_stoken); w := _wallet(s.group_id, s.student_id);
  if w.offer is not null then return _wjson(w); end if;
  if w.chests < 1 then raise exception 'no_chest'; end if;
  ids := array['h_tub','h_tub2','h_kuf','sc_red','sc_grn','sc_str','bl_tur','bl_blu','bl_grn','t_rug','t_pil','t_lamp','t_shelf','t_rehal','t_palm','t_jug',
    'h_ruby','sc_ora','sc_pur','bl_pur','t_globe','t_tea','t_clock','t_quill'];
  select data into group_data from groups where id = s.group_id;
  select x, (select price from _shop(x)) into it, pr from unnest(ids) x
   where not (w.items ? x) and _tent_item_enabled(group_data, x) and (select price from _shop(x)) <= 70 order by random() limit 1;
  if it is null then
    select x, (select price from _shop(x)) into it, pr from unnest(ids) x
     where not (w.items ? x) and _tent_item_enabled(group_data, x) and (select price from _shop(x)) <= 150 order by random() limit 1;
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
end $function$;
