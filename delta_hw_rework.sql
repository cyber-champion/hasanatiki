-- Доработка домашних заданий (2026-12-11):
-- 1) возврат на доработку больше НЕ стирает прежний комментарий учителя (текст и голос);
-- 2) голосовой комментарий учителя не считается файлом ответа ученика (_files_json, проверка «пусто»);
-- 3) при возврате запоминаем, что ученик сдал (prev_note) и когда вернули (returned_at), в списке файлов есть время,
--    чтобы учитель видел «было» и «исправлено»; 4) учителю другой текст уведомления про повторную сдачу.
-- Безопасно запускать повторно.
alter table submissions add column if not exists prev_note text;
alter table submissions add column if not exists returned_at timestamptz;
-- у уже возвращённых работ момент возврата = время проверки
update submissions set returned_at = reviewed_at where status = 'returned' and returned_at is null;

create or replace function _files_json(p_homework uuid, p_student text) returns json
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(json_agg(json_build_object('id', f.id, 'name', f.name, 'mime', f.mime, 'size', f.size, 'at', f.created_at) order by f.created_at), '[]'::json)
    from hw_files f
   where f.homework_id = p_homework and f.ready and f.review_homework_id is null and f.student_id is not distinct from p_student
$$;

create or replace function hw_submit(p_slug text, p_stoken text, p_homework uuid, p_note text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare g groups; a jsonb; sid text; nt text := left(btrim(coalesce(p_note, '')), 1000); was text;
begin
  g := _g(p_slug); a := _actor(g, null, p_stoken); sid := a->>'s';
  if not exists (select 1 from homework where id = p_homework and group_id = g.id) then raise exception 'not_found'; end if;
  if exists (select 1 from submissions where homework_id = p_homework and student_id = sid and status = 'accepted') then raise exception 'accepted'; end if;
  if nt = '' and not exists (select 1 from hw_files where homework_id = p_homework and student_id = sid and ready and review_homework_id is null) then raise exception 'empty'; end if;
  select status into was from submissions where homework_id = p_homework and student_id = sid;
  insert into submissions(homework_id, student_id, note, status) values (p_homework, sid, nt, 'sent')
  on conflict (homework_id, student_id) do update set note = excluded.note, status = 'sent', updated_at = now();
  perform _push(g.id, null, true, false, case when was = 'returned' then 'Задание исправлено и сдано снова' else 'Задание на проверку' end, _sname(g, sid) || ': ' || (select title from homework where id = p_homework), '#/g/' || g.slug || '/hw');
  return json_build_object('ok', true);
end $$;

create or replace function hw_review(p_token text, p_slug text, p_homework uuid, p_student text, p_accept boolean, p_note text, p_points int) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare t teachers; g groups; h homework; s submissions; pts int; idx int; st jsonb; d jsonb; entry jsonb; ver int;
        nt text := left(btrim(coalesce(p_note, '')), 500);
begin
  t := _who(p_token);
  select * into g from groups where slug = lower(btrim(coalesce(p_slug, ''))) for update;
  if not found then raise exception 'not_found'; end if;
  if not _can(t, g.id) then raise exception 'forbidden'; end if;
  select * into h from homework where id = p_homework and group_id = g.id;
  if not found then raise exception 'not_found'; end if;
  if not _student_ok(g, p_student) then raise exception 'no_student'; end if;
  select * into s from submissions where homework_id = h.id and student_id = p_student for update;
  if found and s.status = 'accepted' then return json_build_object('ok', true, 'changed', false); end if;
  if not coalesce(p_accept, false) then
    if s.homework_id is null then raise exception 'not_found'; end if;
    -- прежний комментарий учителя (текст и голос) не затираем, если новый пустой;
    -- при первом возврате запоминаем, что именно ученик сдал (prev_note) и когда вернули (returned_at)
    update submissions set status = 'returned',
           teacher_note = coalesce(nullif(nt, ''), teacher_note),
           prev_note = case when status = 'sent' then note else prev_note end,
           returned_at = case when status = 'sent' then now() else coalesce(returned_at, now()) end,
           reviewed_at = now(), reviewed_by = t.id, updated_at = now()
     where homework_id = h.id and student_id = p_student;
    perform _push(g.id, p_student, false, false, 'Задание вернули на доработку', h.title || coalesce(': ' || nullif(coalesce(nullif(nt, ''), s.teacher_note), ''), ''), '#/g/' || g.slug || '/hw');
    return json_build_object('ok', true, 'changed', true);
  end if;
  pts := greatest(0, least(50, coalesce(p_points, h.points)));
  insert into submissions(homework_id, student_id, status, teacher_note, points, reviewed_at, reviewed_by)
  values (h.id, p_student, 'accepted', nt, pts, now(), t.id)
  on conflict (homework_id, student_id) do update
    set status = 'accepted', teacher_note = excluded.teacher_note, points = excluded.points, reviewed_at = now(), reviewed_by = t.id, updated_at = now();
  ver := g.version;
  select (e.ord - 1)::int into idx from jsonb_array_elements(g.data->'students') with ordinality as e(v, ord) where e.v->>'id' = p_student limit 1;
  st := g.data->'students'->idx; d := g.data;
  if d->'log' is null or jsonb_typeof(d->'log') <> 'array' then d := jsonb_set(d, '{log}', '[]'::jsonb); end if;
  if pts > 0 then
    st := st || jsonb_build_object('x',  coalesce((st->>'x')::numeric, 0)::int + pts,
                                   'xp', coalesce((st->>'xp')::numeric, 0)::int + pts);
    entry := jsonb_build_object('id', encode(extensions.gen_random_bytes(6), 'hex'), 's', p_student, 't', 'x', 'v', pts,
                                'g', encode(extensions.gen_random_bytes(6), 'hex'), 'note', left('ДЗ: ' || h.title, 80),
                                'd', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
    d := jsonb_set(d, '{log}', jsonb_build_array(entry) || (d->'log'));
  end if;
  -- задание «выучить суру»: сура засчитывается автоматически
  if h.sura is not null and not coalesce((st->'sur') ? h.sura, false) then
    st := jsonb_set(st, '{sur}', case when jsonb_typeof(st->'sur') = 'array' then st->'sur' else '[]'::jsonb end || to_jsonb(h.sura));
    entry := jsonb_build_object('id', encode(extensions.gen_random_bytes(6), 'hex'), 's', p_student, 't', 's', 'v', 1,
                                'g', encode(extensions.gen_random_bytes(6), 'hex'), 'note', h.sura,
                                'd', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
    d := jsonb_set(d, '{log}', jsonb_build_array(entry) || (d->'log'));
  end if;
  if st is distinct from g.data->'students'->idx then
    d := jsonb_set(d, array['students', idx::text], st);
    update groups set data = d, version = version + 1, updated_at = now(), updated_by = t.id where id = g.id returning version into ver;
  end if;
  perform _push(g.id, p_student, false, false, 'Задание принято ✅', h.title || case when pts > 0 then ' · +' || pts else '' end, '#/g/' || g.slug || '/hw');
  return json_build_object('ok', true, 'changed', true, 'points', pts, 'version', ver);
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

  -- при возврате на доработку пустой комментарий/голос не затирают прежние (учитель мог оставить их раньше)
  if not p_accept and s.status = 'returned'
     and coalesce(nullif(note_text, ''), s.teacher_note) = s.teacher_note
     and coalesce(p_voice, s.teacher_voice) is not distinct from s.teacher_voice then
    return json_build_object('ok', true, 'changed', false);
  end if;
  review := public.hw_review(p_token, p_slug, h.id, p_student, p_accept, note_text, p_points);
  if (review->>'changed')::boolean then
    update public.submissions
       set teacher_voice = case when p_accept then p_voice else coalesce(p_voice, teacher_voice) end
     where homework_id = h.id and student_id = p_student;
  end if;
  return review;
end $$;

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
             select json_build_object('status', s.status, 'note', s.note, 'teacher_note', s.teacher_note, 'teacher_voice', s.teacher_voice, 'points', s.points, 'updated_at', s.updated_at, 'returned_at', s.returned_at, 'prev_note', s.prev_note)
               from submissions s where s.homework_id = h.id and s.student_id = sid) end as my,
           case when sid is not null then _files_json(h.id, sid) end as my_files,
           case when tid is not null then (
             select coalesce(json_agg(json_build_object('student_id', s.student_id, 'status', s.status, 'note', s.note,
                      'teacher_note', s.teacher_note, 'teacher_voice', s.teacher_voice, 'points', s.points, 'updated_at', s.updated_at, 'returned_at', s.returned_at, 'prev_note', s.prev_note,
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

grant execute on function public.hw_review_feedback(text,text,uuid,text,boolean,text,integer,uuid) to anon, authenticated;
