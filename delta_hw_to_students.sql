-- Задание можно выдать не всей группе, а выбранным ученикам (2026-12-12).
-- Нужно, когда в группе есть ученики, которым часть заданий не нужна (общая группа двух учителей, разные уровни и т.п.).
-- homework.to_students: список id учеников; NULL = всей группе (как раньше, у всех старых заданий).
-- Ученик и родитель видят только задания «всем» и адресованные им; сдать чужое задание нельзя.
-- Пуш о новом задании уходит только адресатам; пуш родителям группы для таких заданий не шлётся.
-- Безопасно запускать повторно.
alter table public.homework add column if not exists to_students text[];

drop function if exists public.hw_save(text, text, uuid, text, text, date, int, text, int);
create or replace function public.hw_save(p_token text, p_slug text, p_id uuid, p_title text, p_body text, p_due date, p_points int, p_sura text default null, p_listen int default null, p_to text[] default null) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare t teachers; g groups; ttl text := btrim(coalesce(p_title, '')); pts int := greatest(0, least(50, coalesce(p_points, 0))); hid uuid;
        sr text := nullif(left(btrim(coalesce(p_sura, '')), 60), '');
        ls int := case when coalesce(p_listen, 0) > 0 then least(p_listen, 500) end;
        ids text[]; one text;
begin
  t := _who(p_token); g := _g(p_slug);
  if not _can(t, g.id) then raise exception 'forbidden'; end if;
  if ttl = '' or length(ttl) > 120 then raise exception 'bad_name'; end if;
  if length(coalesce(p_body, '')) > 4000 then raise exception 'too_large'; end if;
  if p_to is not null and cardinality(p_to) > 0 then
    select array_agg(distinct e->>'id') into ids
      from jsonb_array_elements(case when jsonb_typeof(g.data->'students') = 'array' then g.data->'students' else '[]'::jsonb end) e
     where (e->>'id') = any(p_to) and coalesce(e->>'hid', 'false') <> 'true';
    if ids is null then raise exception 'no_student'; end if;
  end if;
  if p_id is null then
    insert into homework(group_id, title, body, due, points, created_by, sura, listen, to_students)
    values (g.id, ttl, coalesce(p_body, ''), p_due, pts, t.id, sr, ls, ids) returning id into hid;
    if ids is null then
      perform _push(g.id, null, false, true, 'Новое задание 📚', ttl, '#/g/' || g.slug || '/hw');
    else
      foreach one in array ids loop
        perform _push(g.id, one, false, false, 'Новое задание 📚', ttl, '#/g/' || g.slug || '/hw');
      end loop;
    end if;
  else
    update homework set title = ttl, body = coalesce(p_body, ''), due = p_due, points = pts, sura = sr, listen = ls, to_students = ids
     where id = p_id and group_id = g.id returning id into hid;
    if hid is null then raise exception 'not_found'; end if;
  end if;
  return json_build_object('id', hid);
end $$;
revoke all on function public.hw_save(text, text, uuid, text, text, date, int, text, int, text[]) from public;
grant execute on function public.hw_save(text, text, uuid, text, text, date, int, text, int, text[]) to anon, authenticated;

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
           case when tid is not null then h.to_students end as to_students,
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
       and (tid is not null or h.to_students is null or sid = any(h.to_students))
     order by h.created_at desc
     limit 60) x;
  return json_build_object('role', case when tid is not null then 'teacher' when v ? 's' then 'student' else 'parent' end,
                           'student_id', sid, 'items', items,
                           'msg_unread', case when tid is not null then _msg_unread(g.id, null, 't') when v ? 's' then _msg_unread(g.id, sid, 's') else _msg_unread(g.id, 'p:' || sid, 's') end,
                           'msg_last_at', case when tid is not null then _msg_unread_last(g.id, null, 't') when v ? 's' then _msg_unread_last(g.id, sid, 's') else _msg_unread_last(g.id, 'p:' || sid, 's') end);
end $function$
;

create or replace function hw_submit(p_slug text, p_stoken text, p_homework uuid, p_note text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare g groups; a jsonb; sid text; nt text := left(btrim(coalesce(p_note, '')), 1000); was text;
begin
  g := _g(p_slug); a := _actor(g, null, p_stoken); sid := a->>'s';
  if not exists (select 1 from homework where id = p_homework and group_id = g.id and (to_students is null or sid = any(to_students))) then raise exception 'not_found'; end if;
  if exists (select 1 from submissions where homework_id = p_homework and student_id = sid and status = 'accepted') then raise exception 'accepted'; end if;
  if nt = '' and not exists (select 1 from hw_files where homework_id = p_homework and student_id = sid and ready and review_homework_id is null) then raise exception 'empty'; end if;
  select status into was from submissions where homework_id = p_homework and student_id = sid;
  insert into submissions(homework_id, student_id, note, status) values (p_homework, sid, nt, 'sent')
  on conflict (homework_id, student_id) do update set note = excluded.note, status = 'sent', updated_at = now();
  perform _push(g.id, null, true, false, case when was = 'returned' then 'Задание исправлено и сдано снова' else 'Задание на проверку' end, _sname(g, sid) || ': ' || (select title from homework where id = p_homework), '#/g/' || g.slug || '/hw');
  return json_build_object('ok', true);
end $$;

create or replace function file_begin(p_slug text, p_homework uuid, p_name text, p_mime text, p_size bigint, p_token text default null, p_stoken text default null) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare g groups; a jsonb; sid text; ext text; pth text; fid uuid; nm text := left(btrim(coalesce(p_name, '')), 120);
begin
  g := _g(p_slug); a := _actor(g, p_token, p_stoken); sid := a->>'s';
  if not exists (select 1 from homework where id = p_homework and group_id = g.id) then raise exception 'not_found'; end if;
  if nm = '' then nm := 'файл'; end if;
  if p_size is null or p_size <= 0 or p_size > 26214400 then raise exception 'file_too_large'; end if;
  delete from hw_files where not ready and created_at < now() - interval '1 day';
  if (select coalesce(sum(size), 0) from hw_files where group_id = g.id) + p_size > 419430400
     or (select coalesce(sum(size), 0) from hw_files) + p_size > 943718400 then raise exception 'quota'; end if;
  if sid is null then
    if (select count(*) from hw_files where homework_id = p_homework and student_id is null) >= 12 then raise exception 'too_many'; end if;
  else
    if not exists (select 1 from homework where id = p_homework and (to_students is null or sid = any(to_students))) then raise exception 'not_found'; end if;
    if exists (select 1 from submissions where homework_id = p_homework and student_id = sid and status = 'accepted') then raise exception 'accepted'; end if;
    if (select count(*) from hw_files where homework_id = p_homework and student_id = sid) >= 6 then raise exception 'too_many'; end if;
  end if;
  ext := lower(substring(nm from '\.([A-Za-z0-9]{1,8})$'));
  pth := g.id::text || '/' || encode(extensions.gen_random_bytes(16), 'hex') || coalesce('.' || ext, '');
  insert into hw_files(group_id, homework_id, student_id, path, name, mime, size)
  values (g.id, p_homework, sid, pth, nm, left(coalesce(p_mime, ''), 100), p_size) returning id into fid;
  perform _ticket(pth, 'w', 20);
  return json_build_object('id', fid, 'path', pth);
end $$;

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
    from (select * from homework where group_id = p.group_id and (to_students is null or p.student_id = any(to_students)) order by created_at desc, id limit 20) h
    left join submissions s on s.homework_id = h.id and s.student_id = p.student_id
  );
end $function$;

create or replace function parent_view(p_ptoken text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare p parent_sessions; g groups;
begin
  select * into p from parent_sessions where token_hash = _hash(p_ptoken) and expires_at > now();
  if not found then raise exception 'pauth'; end if;
  select * into g from groups where id = p.group_id;
  if not _student_ok(g, p.student_id) then raise exception 'pauth'; end if;
  return json_build_object('slug', g.slug, 'name', g.name, 'student_id', p.student_id, 'data', g.data,
    'unread', _msg_unread(g.id, 'p:' || p.student_id, 's'),
    'img', (select img from student_avatars where group_id = g.id and student_id = p.student_id),
    'act', (select json_build_object(
              'v7', coalesce(sum(visits) filter (where day > _today() - 7), 0), 's7', coalesce(sum(secs) filter (where day > _today() - 7), 0),
              'd7', count(*) filter (where day > _today() - 7 and (visits > 0 or secs > 0)),
              'last', max(last_at)) from student_activity where group_id = g.id and student_id = p.student_id),
    'les', (select json_build_object('n', count(*) filter (where best_stars > 0), 'stars', coalesce(sum(best_stars), 0))
              from lesson_progress where group_id = g.id and student_id = p.student_id),
    'hw', (select coalesce(json_agg(json_build_object('title', h.title, 'due', h.due, 'points', h.points, 'created_at', h.created_at,
                    'status', s.status, 'teacher_note', s.teacher_note, 'got', s.points) order by h.created_at desc), '[]'::json)
             from (select * from homework where group_id = g.id and (to_students is null or p.student_id = any(to_students)) order by created_at desc limit 15) h
             left join submissions s on s.homework_id = h.id and s.student_id = p.student_id));
end $$;

create or replace function public._push_parent_homework() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  if new.to_students is not null then return new; end if;     -- задание выбранным ученикам: родителям всей группы не шлём
  insert into push_queue(group_id, to_parents, title, body, url)
  values (new.group_id, true, 'Новое задание у ребёнка 📚', new.title, '#/parent/hw/' || new.id);
  return new;
end $$;

