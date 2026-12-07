-- Родитель, учитель и ученик группы могут ПОСМОТРЕТЬ город ученика (только чтение, если город у него включён).
create or replace function public.oasis_city_peek(p_slug text, p_token text, p_stoken text, p_ptoken text, p_student text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
declare g groups; v jsonb; c oasis_cities; map jsonb; residents integer;
begin
  select * into g from groups where slug = lower(btrim(coalesce(p_slug, '')));
  if not found then raise exception 'not_found'; end if;
  v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then raise exception 'auth'; end if;
  if not _student_ok(g, p_student) or not _oasis_city_enabled(g, p_student) then
    return jsonb_build_object('off', true);
  end if;
  select * into c from oasis_cities where group_id = g.id and student_id = p_student;
  map := coalesce(c.plots, '{"0":"road"}'::jsonb);
  select least(
    coalesce(sum(case val when 'house' then 4 when 'tower' then 12 else 0 end), 0),
    count(*) filter (where val = 'well') * 12,
    count(*) filter (where val = 'road') * 12) into residents from jsonb_each_text(map) as plot(k, val);
  return jsonb_build_object('off', false, 'plots', map, 'population', coalesce(residents, 0), 'specialty', c.specialty);
end $$;

revoke all on function public.oasis_city_peek(text, text, text, text, text) from public;
grant execute on function public.oasis_city_peek(text, text, text, text, text) to anon, authenticated;
