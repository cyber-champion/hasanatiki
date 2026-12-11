-- Чат: изменить своё сообщение (текст). Правила те же, что у удаления: своё — ученик, родитель, учитель (только написанное им самим).
-- Объявления (ann) не редактируются. В сообщении появляется пометка «изменено».
alter table public.messages add column if not exists edited_at timestamptz;

create or replace function public._msg_json(m messages) returns json
language sql stable security definer set search_path = public, extensions as $$
  select json_build_object('id', m.id, 'by_teacher', m.by_teacher, 'body', m.body, 'dur', m.dur, 'sura', m.sura, 'created_at', m.created_at,
    'ann', m.ann, 'edited', m.edited_at,
    'teacher', (select t.name from teachers t where t.id = m.teacher_id),
    'file', (select json_build_object('id', f.id, 'name', f.name, 'mime', f.mime, 'size', f.size) from hw_files f where f.id = m.file_id and f.ready))
$$;

create or replace function public.msg_edit(p_slug text, p_id uuid, p_body text, p_token text default null, p_stoken text default null, p_ptoken text default null)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare g groups; v jsonb; m messages; bd text := left(btrim(coalesce(p_body, '')), 2000);
begin
  g := _g(p_slug); v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then raise exception 'auth'; end if;
  select * into m from messages where id = p_id and group_id = g.id for update;
  if not found then raise exception 'not_found'; end if;
  if v ? 't' then
    if not m.by_teacher or m.teacher_id is distinct from (v->>'t')::uuid then raise exception 'forbidden'; end if;
  elsif v ? 's' then
    if m.by_teacher or m.student_id is distinct from (v->>'s') then raise exception 'forbidden'; end if;
  else
    if m.by_teacher or m.student_id is distinct from 'p:' || (v->>'p') then raise exception 'forbidden'; end if;
  end if;
  if coalesce(m.ann, false) then raise exception 'forbidden'; end if;
  if bd = '' and m.file_id is null then raise exception 'empty'; end if;
  if bd is distinct from m.body then
    update messages set body = bd, edited_at = now() where id = m.id returning * into m;
  end if;
  return _msg_json(m);
end $$;
revoke all on function public.msg_edit(text, uuid, text, text, text, text) from public;
grant execute on function public.msg_edit(text, uuid, text, text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';
