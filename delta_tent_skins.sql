-- Keep the existing catalog and purchase/equip procedures, adding an independent tent appearance slot.
do $tent_skins$
declare
  source text;
  patched text;
  catalog_end constant text := $catalog$('t_big','tent','d',1800)$catalog$;
  catalog_with_palettes constant text := $catalog$('t_big','tent','d',1800),
    ('ts_oasis','tent_skin','d',60),
    ('ts_sunset','tent_skin','d',90),
    ('ts_stars','tent_skin','d',140)$catalog$;
  old_slots constant text := $slots$in ('hat','sc','bl')$slots$;
  new_slots constant text := $slots$in ('hat','sc','bl','tent_skin')$slots$;
  signature regprocedure;
begin
  source := pg_get_functiondef('public._shop(text)'::regprocedure);
  if strpos(source,catalog_with_palettes)=0 then
    patched := replace(source,catalog_end,catalog_with_palettes);
    if patched=source then raise exception 'shop catalog source changed'; end if;
    execute patched;
  end if;
  foreach signature in array array['public.shop_buy(text,text,text)'::regprocedure,'public.shop_equip(text,text,text,text)'::regprocedure] loop
    source := pg_get_functiondef(signature);
    if strpos(source,new_slots)=0 then
      patched := replace(source,old_slots,new_slots);
      if patched=source then raise exception 'shop slots source changed'; end if;
      execute patched;
    end if;
  end loop;
end $tent_skins$;

create or replace function public._tent_item_enabled(p_data jsonb, p_item text) returns boolean
language sql immutable set search_path = '' as $function$
  select case when p_item in ('ts_oasis','ts_sunset','ts_stars')
    then coalesce(p_data->'tentSkins','false'::jsonb) = 'true'::jsonb
    else coalesce(p_data->'tentExtras','true'::jsonb) <> 'false'::jsonb
         or p_item not in ('t_globe','t_tea','t_clock','t_quill','t_map','t_bird','t_scope',
                           't_pot','t_kaaba','t_moon','t_fount','t_cup','t_big')
  end
$function$;

revoke all on function public._tent_item_enabled(jsonb,text) from public, anon, authenticated;
