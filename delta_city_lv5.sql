-- 5 уровней улучшения зданий + история фиников и жемчужин.
-- Улучшение: база × 2 / × 4 / × 8 / × 16. Работа и радость ×1,5 / ×2 / ×3 / ×4;
-- дом 4/6/9/13/18 жителей; башня и колодец 12/18/27/40/56.
-- Безопасно запускать повторно.
create or replace function _cl_lv(lv jsonb, k text) returns int language sql immutable as $$
  select case lv->>k when '2' then 2 when '3' then 3 when '4' then 4 when '5' then 5 else 1 end $$;
create or replace function _cl_mult(l int) returns numeric language sql immutable as $$
  select (array[1,1.5,2,3,4])[least(5,greatest(1,l))] $$;
create or replace function _cl_cap(p_code text, l int) returns int language sql immutable as $$
  select case p_code when 'house' then (array[4,6,9,13,18])[least(5,greatest(1,l))]
                     when 'tower' then (array[12,18,27,40,56])[least(5,greatest(1,l))] else 0 end $$;
create or replace function _cl_water(l int) returns int language sql immutable as $$
  select (array[12,18,27,40,56])[least(5,greatest(1,l))] $$;
create or replace function _city_up_cost(p_code text, p_lv int) returns int language sql immutable as $$
  select (c.cost * (array[2,4,8,16])[least(4,greatest(1,p_lv))])::int from _oasis_city_catalog() c where c.code=p_code $$;

do $x$
declare d text; r text;
begin
  d := pg_get_functiondef('public.oasis_city(text,text,text,text,integer)'::regprocedure);
  if position('cur_lv >= 5' in d) > 0 then
    raise notice 'oasis_city: already';
  else
    r := replace(d, 'if cur_lv >= 4 then raise exception', 'if cur_lv >= 5 then raise exception');
    r := replace(r, 'filter (where _cl_lv(c.levels,k)<4)', 'filter (where _cl_lv(c.levels,k)<5)');
    if position('cur_lv >= 5' in r) = 0 or position('<5)' in r) = 0 then raise exception 'patch_failed'; end if;
    execute r;
  end if;
end $x$;

-- История: что и на что потрачено или получено (фиников и жемчужин).
create or replace function wallet_history(p_slug text, p_token text, p_stoken text, p_ptoken text, p_student text default null, p_limit int default 80) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare g groups; v jsonb; sid text; lim int := least(200, greatest(10, coalesce(p_limit, 80)));
begin
  select * into g from groups where slug = lower(btrim(coalesce(p_slug, '')));
  if not found then raise exception 'not_found'; end if;
  v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then raise exception 'auth'; end if;
  sid := coalesce(v->>'s', v->>'p', p_student);
  if v ? 't' then sid := p_student; end if;
  if sid is null or not _student_ok(g, sid) then raise exception 'bad_input'; end if;
  return json_build_object(
    'rows', coalesce((select json_agg(r) from (
        select created_at as at, kind, dates, pearls, note from wallet_log
         where group_id = g.id and student_id = sid order by created_at desc, id desc limit lim) r), '[]'::json),
    'tot', (select json_build_object(
        'd_in',  coalesce(sum(dates)  filter (where dates  > 0), 0), 'd_out', coalesce(-sum(dates)  filter (where dates  < 0), 0),
        'p_in',  coalesce(sum(pearls) filter (where pearls > 0), 0), 'p_out', coalesce(-sum(pearls) filter (where pearls < 0), 0))
        from wallet_log where group_id = g.id and student_id = sid));
end $$;
revoke all on function wallet_history(text, text, text, text, text, int) from public;
grant execute on function wallet_history(text, text, text, text, text, int) to anon, authenticated;
notify pgrst, 'reload schema';
