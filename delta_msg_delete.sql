-- Чат: удалить своё сообщение у всех. Только добавляет функцию, существующее не меняет.
-- Удалять можно только своё: ученик — своё, родитель — своё, учитель — написанное им самим.
create or replace function public.msg_delete(p_slug text, p_id uuid, p_token text default null, p_stoken text default null, p_ptoken text default null)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare g groups; v jsonb; m messages;
begin
  g := _g(p_slug); v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then raise exception 'auth'; end if;
  select * into m from messages where id = p_id and group_id = g.id;
  if not found then raise exception 'not_found'; end if;
  if v ? 't' then
    if not m.by_teacher or m.teacher_id is distinct from (v->>'t')::uuid then raise exception 'forbidden'; end if;
  elsif v ? 's' then
    if m.by_teacher or m.student_id is distinct from (v->>'s') then raise exception 'forbidden'; end if;
  else
    if m.by_teacher or m.student_id is distinct from 'p:' || (v->>'p') then raise exception 'forbidden'; end if;
  end if;
  delete from messages where id = m.id;
  if m.file_id is not null then delete from hw_files where id = m.file_id; end if;
  return json_build_object('ok', true);
end $$;
revoke all on function public.msg_delete(text, uuid, text, text, text) from public;
grant execute on function public.msg_delete(text, uuid, text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';
