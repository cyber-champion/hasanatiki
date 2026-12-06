-- Голосовой комментарий учителя к ответу, с доступом для ученика и родителя.
alter table public.hw_files
  add column if not exists review_homework_id uuid references public.homework(id) on delete cascade;
alter table public.submissions
  add column if not exists teacher_voice uuid references public.hw_files(id) on delete set null;
create index if not exists hw_files_review_homework_idx on public.hw_files(review_homework_id)
  where review_homework_id is not null;
create index if not exists submissions_teacher_voice_idx on public.submissions(teacher_voice)
  where teacher_voice is not null;

create or replace function public.hw_review_voice_begin(
  p_token text, p_slug text, p_homework uuid, p_student text,
  p_name text, p_mime text, p_size bigint
) returns json
language plpgsql security definer set search_path = '' as $$
declare
  g public.groups;
  t public.teachers;
  upload json;
begin
  t := public._who(p_token);
  g := public._g(p_slug);
  if public._can(t, g.id) is not true then raise exception 'forbidden'; end if;
  if public._student_ok(g, p_student) is not true then raise exception 'no_student'; end if;
  if coalesce(p_mime, '') !~ '^audio/[a-zA-Z0-9.+-]+$' then raise exception 'bad_input'; end if;
  if not exists (
    select 1 from public.submissions s join public.homework h on h.id = s.homework_id
     where h.id = p_homework and h.group_id = g.id and s.student_id = p_student
  ) then raise exception 'not_found'; end if;

  upload := public.msg_file_begin(p_slug, p_student, p_name, p_mime, p_size, p_token, null);
  update public.hw_files set review_homework_id = p_homework where id = (upload->>'id')::uuid;
  return upload;
end $$;

create or replace function public.hw_review_feedback(
  p_token text, p_slug text, p_homework uuid, p_student text,
  p_accept boolean, p_note text, p_points integer, p_voice uuid
) returns json
language plpgsql security definer set search_path = '' as $$
declare
  t public.teachers;
  g public.groups;
  h public.homework;
  s public.submissions;
  review json;
  note_text text := left(btrim(coalesce(p_note, '')), 500);
begin
  t := public._who(p_token);
  select * into g from public.groups where slug = lower(btrim(coalesce(p_slug, ''))) for update;
  if not found then raise exception 'not_found'; end if;
  if public._can(t, g.id) is not true then raise exception 'forbidden'; end if;
  if public._student_ok(g, p_student) is not true then raise exception 'no_student'; end if;
  select * into h from public.homework where id = p_homework and group_id = g.id;
  if not found then raise exception 'not_found'; end if;
  select * into s from public.submissions
   where homework_id = h.id and student_id = p_student for update;

  if p_accept is null then
    if s.homework_id is null then raise exception 'not_found'; end if;
    if note_text = '' and p_voice is null then raise exception 'empty'; end if;
  elsif s.status = 'accepted' then
    return json_build_object('ok', true, 'changed', false);
  end if;

  if p_voice is not null and not exists (
    select 1 from public.hw_files f
     where f.id = p_voice and f.group_id = g.id and f.review_homework_id = h.id
       and f.student_id = p_student and f.by_teacher and f.ready and f.mime like 'audio/%'
  ) then raise exception 'not_found'; end if;

  if p_accept is null then
    if s.teacher_note = note_text and s.teacher_voice is not distinct from p_voice then
      return json_build_object('ok', true, 'changed', false);
    end if;
    update public.submissions set teacher_note = note_text, teacher_voice = p_voice
     where homework_id = h.id and student_id = p_student;
    perform public._push(g.id, p_student, false, false, 'Комментарий учителя',
                         h.title, '#/g/' || g.slug || '/hw');
    return json_build_object('ok', true, 'changed', true);
  end if;

  if not p_accept and s.status = 'returned'
     and s.teacher_note = note_text and s.teacher_voice is not distinct from p_voice then
    return json_build_object('ok', true, 'changed', false);
  end if;
  review := public.hw_review(p_token, p_slug, h.id, p_student, p_accept, note_text, p_points);
  if (review->>'changed')::boolean then
    update public.submissions set teacher_voice = p_voice where homework_id = h.id and student_id = p_student;
  end if;
  return review;
end $$;

create or replace function public.hw_review_voice_get(
  p_slug text, p_id uuid, p_token text default null, p_stoken text default null, p_ptoken text default null
) returns json
language plpgsql security definer set search_path = '' as $$
declare
  g public.groups;
  v jsonb;
  clip public.hw_files;
begin
  g := public._g(p_slug);
  v := public._viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then raise exception 'forbidden'; end if;

  select f.* into clip from public.hw_files f
  join public.submissions s on s.teacher_voice = f.id and s.homework_id = f.review_homework_id
    and s.student_id = f.student_id
   where f.id = p_id and f.group_id = g.id and f.ready and f.by_teacher
     and (v ? 't' or f.student_id = coalesce(v->>'s', v->>'p'));
  if not found then raise exception 'not_found'; end if;

  perform public._ticket(clip.path, 'r', 15);
  return json_build_object('path', clip.path, 'name', clip.name, 'mime', clip.mime, 'size', clip.size);
end $$;

revoke all on function public.hw_review_voice_begin(text,text,uuid,text,text,text,bigint) from public;
revoke all on function public.hw_review_feedback(text,text,uuid,text,boolean,text,integer,uuid) from public;
revoke all on function public.hw_review_voice_get(text,uuid,text,text,text) from public;
grant execute on function public.hw_review_voice_begin(text,text,uuid,text,text,text,bigint) to anon, authenticated;
grant execute on function public.hw_review_feedback(text,text,uuid,text,boolean,text,integer,uuid) to anon, authenticated;
grant execute on function public.hw_review_voice_get(text,uuid,text,text,text) to anon, authenticated;

CREATE OR REPLACE FUNCTION public.hw_list(p_slug text, p_token text DEFAULT NULL::text, p_stoken text DEFAULT NULL::text, p_ptoken text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare g groups; v jsonb; tid text; sid text; items json;
begin
  g := _g(p_slug);
  v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then return json_build_object('role', 'guest', 'items', '[]'::json, 'msg_unread', 0); end if;
  tid := v->>'t'; sid := coalesce(v->>'s', v->>'p');
  select coalesce(json_agg(row_to_json(x) order by x.created_at desc), '[]'::json) into items from (
    select h.id, h.title, h.body, h.due, h.points, h.sura, h.listen, h.created_at,
           case when sid is not null and h.listen is not null and h.sura is not null then (
             select count(*) from listens l where l.group_id = g.id and l.student_id = sid and l.sura = h.sura and l.at >= h.created_at) end as my_listens,
           case when tid is not null and h.listen is not null and h.sura is not null then (
             select coalesce(json_object_agg(q.student_id, q.n), '{}'::json) from (
               select l.student_id, count(*) as n from listens l
                where l.group_id = g.id and l.sura = h.sura and l.at >= h.created_at group by l.student_id) q) end as listens,
           _files_json(h.id, null) as files,
           case when sid is not null then (
             select json_build_object('status', s.status, 'note', s.note, 'teacher_note', s.teacher_note, 'teacher_voice', s.teacher_voice, 'points', s.points, 'updated_at', s.updated_at)
               from submissions s where s.homework_id = h.id and s.student_id = sid) end as my,
           case when sid is not null then _files_json(h.id, sid) end as my_files,
           case when tid is not null then (
             select coalesce(json_agg(json_build_object('student_id', s.student_id, 'status', s.status, 'note', s.note,
                      'teacher_note', s.teacher_note, 'teacher_voice', s.teacher_voice, 'points', s.points, 'updated_at', s.updated_at,
                      'files', _files_json(h.id, s.student_id)) order by s.updated_at desc), '[]'::json)
               from submissions s where s.homework_id = h.id) end as subs
      from homework h
     where h.group_id = g.id
     order by h.created_at desc
     limit 60) x;
  return json_build_object('role', case when tid is not null then 'teacher' when v ? 's' then 'student' else 'parent' end,
                           'student_id', sid, 'items', items,
                           'msg_unread', case when tid is not null then _msg_unread(g.id, null, 't') when v ? 's' then _msg_unread(g.id, sid, 's') else _msg_unread(g.id, 'p:' || sid, 's') end);
end $function$;

CREATE OR REPLACE FUNCTION public.parent_homework_updates(p_ptoken text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare p parent_sessions; g groups;
begin
  select * into p from parent_sessions where token_hash = _hash(p_ptoken) and expires_at > now();
  if not found then raise exception 'pauth'; end if;
  select * into g from groups where id = p.group_id;
  if _student_ok(g, p.student_id) is not true then raise exception 'pauth'; end if;
  return (
    select coalesce(json_agg(json_build_object(
      'id', h.id, 'title', h.title, 'body', h.body, 'due', h.due, 'points', h.points,
      'created_at', h.created_at, 'status', s.status, 'teacher_note', s.teacher_note, 'teacher_voice', s.teacher_voice, 'got', s.points
    ) order by h.created_at desc, h.id), '[]'::json)
    from (select * from homework where group_id = p.group_id order by created_at desc, id limit 20) h
    left join submissions s on s.homework_id = h.id and s.student_id = p.student_id
  );
end $function$;

CREATE OR REPLACE FUNCTION public.file_get(p_slug text, p_id uuid, p_token text DEFAULT NULL::text, p_stoken text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare g groups; a jsonb; f hw_files;
begin
  g := _g(p_slug);
  select * into f from hw_files where id = p_id and group_id = g.id and ready and review_homework_id is null;
  if not found then raise exception 'not_found'; end if;
  if f.student_id is not null then
    a := _actor(g, p_token, p_stoken);
    if a->>'t' is null and (a->>'s') is distinct from f.student_id then raise exception 'forbidden'; end if;
  end if;
  perform _ticket(f.path, 'r', 15);
  return json_build_object('path', f.path, 'name', f.name, 'mime', f.mime, 'size', f.size);
end $function$;

CREATE OR REPLACE FUNCTION public.file_delete(p_slug text, p_id uuid, p_token text DEFAULT NULL::text, p_stoken text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare g groups; a jsonb; f hw_files;
begin
  g := _g(p_slug); a := _actor(g, p_token, p_stoken);
  select * into f from hw_files where id = p_id and group_id = g.id;
  if not found or f.review_homework_id is not null then raise exception 'not_found'; end if;
  if a->>'t' is null then
    if f.student_id is distinct from (a->>'s') then raise exception 'forbidden'; end if;
    if exists (select 1 from submissions where homework_id = f.homework_id and student_id = f.student_id and status = 'accepted') then raise exception 'accepted'; end if;
  end if;
  delete from hw_files where id = f.id;
  return json_build_object('ok', true);
end $function$;
