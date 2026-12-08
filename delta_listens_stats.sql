-- Учитель видит, сколько раз каждый ученик прослушал каждую суру (для приёма суры). Только чтение, только учитель.
create or replace function public.listens_stats(p_slug text, p_token text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
declare g groups; v jsonb; r jsonb;
begin
  select * into g from groups where slug = lower(btrim(coalesce(p_slug, '')));
  if not found then raise exception 'not_found'; end if;
  v := _viewer(g, p_token, null, null);
  if v is null or v->>'t' is null then raise exception 'forbidden'; end if;
  select coalesce(jsonb_object_agg(b.sid, b.per), '{}'::jsonb) into r from (
    select a.student_id as sid, jsonb_object_agg(a.sura, a.n) as per from (
      select student_id, sura, count(*) as n from listens where group_id = g.id group by student_id, sura) a
    group by a.student_id) b;
  return r;
end $$;

revoke all on function public.listens_stats(text, text) from public;
grant execute on function public.listens_stats(text, text) to anon, authenticated;
