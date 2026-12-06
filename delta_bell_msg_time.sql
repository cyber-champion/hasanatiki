-- Колокольчик: время последнего непрочитанного сообщения (раньше показывалось время открытия колокольчика).
-- Переопределяет hw_list из delta_review_voice.sql, добавляя поле msg_last_at. Остальное без изменений.

create or replace function public._msg_unread_last(p_group uuid, p_student text, p_side text) returns timestamptz
language sql stable security definer set search_path = public, extensions as $$
  select max(m.created_at) from messages m
   where m.group_id = p_group and (p_student is null or m.student_id = p_student)
     and m.by_teacher = (p_side = 's')
     and m.created_at > coalesce((select r.at from msg_reads r where r.group_id = m.group_id and r.student_id = m.student_id and r.side = p_side), '-infinity')
$$;
revoke all on function public._msg_unread_last(uuid, text, text) from public, anon, authenticated;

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
                           'msg_unread', case when tid is not null then _msg_unread(g.id, null, 't') when v ? 's' then _msg_unread(g.id, sid, 's') else _msg_unread(g.id, 'p:' || sid, 's') end,
                           'msg_last_at', case when tid is not null then _msg_unread_last(g.id, null, 't') when v ? 's' then _msg_unread_last(g.id, sid, 's') else _msg_unread_last(g.id, 'p:' || sid, 's') end);
end $function$;
