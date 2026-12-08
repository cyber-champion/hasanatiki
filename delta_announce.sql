-- Объявления учителя: одно сообщение всем ученикам группы или выбранным.
-- Объявление приходит как сообщение в чат ученика (с пометкой ann) и как push-уведомление.
-- К объявлению можно приложить фото (файл учителя без привязки к ученику: читается через file_get).
-- Применять в Supabase → SQL Editor → Run. Безопасно запускать повторно.

alter table messages add column if not exists ann boolean not null default false;

create or replace function _msg_json(m messages) returns json
language sql stable security definer set search_path = public, extensions as $$
  select json_build_object('id', m.id, 'by_teacher', m.by_teacher, 'body', m.body, 'dur', m.dur, 'sura', m.sura, 'created_at', m.created_at,
    'ann', m.ann,
    'teacher', (select t.name from teachers t where t.id = m.teacher_id),
    'file', (select json_build_object('id', f.id, 'name', f.name, 'mime', f.mime, 'size', f.size) from hw_files f where f.id = m.file_id and f.ready))
$$;

-- Загрузка фото к объявлению (только учитель). Дальше как у обычных файлов: загрузка в Storage → file_done.
create or replace function ann_file_begin(p_slug text, p_name text, p_mime text, p_size bigint, p_token text default null) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare g groups; a jsonb; ext text; pth text; fid uuid; nm text := left(btrim(coalesce(p_name, '')), 120);
begin
  g := _g(p_slug); a := _actor(g, p_token, null);
  if a->>'t' is null then raise exception 'forbidden'; end if;
  if nm = '' then nm := 'фото'; end if;
  if p_size is null or p_size <= 0 or p_size > 26214400 then raise exception 'file_too_large'; end if;
  delete from hw_files where not ready and created_at < now() - interval '1 day';
  if (select coalesce(sum(size), 0) from hw_files where group_id = g.id) + p_size > 419430400
     or (select coalesce(sum(size), 0) from hw_files) + p_size > 943718400 then raise exception 'quota'; end if;
  ext := lower(substring(nm from '\.([A-Za-z0-9]{1,8})$'));
  pth := g.id::text || '/' || encode(extensions.gen_random_bytes(16), 'hex') || coalesce('.' || ext, '');
  insert into hw_files(group_id, homework_id, student_id, by_teacher, path, name, mime, size)
  values (g.id, null, null, true, pth, nm, left(coalesce(p_mime, ''), 100), p_size) returning id into fid;
  perform _ticket(pth, 'w', 20);
  return json_build_object('id', fid, 'path', pth);
end $$;

-- Отправка объявления. p_students пусто или null — всем ученикам группы, иначе только выбранным.
drop function if exists ann_send(text, text, uuid, text[], text);
create or replace function ann_send(p_slug text, p_body text, p_file uuid default null, p_students text[] default null, p_token text default null, p_dur int default null) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare g groups; a jsonb; bd text := left(btrim(coalesce(p_body, '')), 2000);
        ids text[]; total int; sid text; what text; ttl text;
begin
  g := _g(p_slug); a := _actor(g, p_token, null);
  if a->>'t' is null then raise exception 'forbidden'; end if;
  if bd = '' and p_file is null then raise exception 'empty'; end if;
  if p_file is not null and not exists (select 1 from hw_files where id = p_file and group_id = g.id and student_id is null
                                         and by_teacher and homework_id is null and ready) then raise exception 'not_found'; end if;
  if (select count(*) from messages where group_id = g.id and ann and created_at > now() - interval '1 minute') >= 200 then raise exception 'slow'; end if;
  select count(*)::int into total from jsonb_array_elements(coalesce(g.data->'students', '[]'::jsonb)) e
   where coalesce(e->>'hid', '') not in ('true', '1');
  select array_agg(e->>'id') into ids from jsonb_array_elements(coalesce(g.data->'students', '[]'::jsonb)) e
   where coalesce(e->>'hid', '') not in ('true', '1')
     and (p_students is null or cardinality(p_students) = 0 or (e->>'id') = any(p_students));
  if ids is null then raise exception 'no_student'; end if;
  foreach sid in array ids loop
    insert into messages(group_id, student_id, by_teacher, teacher_id, body, file_id, dur, ann)
    values (g.id, sid, true, (a->>'t')::uuid, bd, p_file, case when p_file is null or p_dur is null then null else greatest(0, least(3600, p_dur)) end, true);
  end loop;
  what := case when bd <> '' then left(bd, 120) when p_dur is not null then '🎙 Голосовое объявление' else '📷 Фото' end;
  ttl := '📢 ' || g.name;
  if cardinality(ids) >= total then
    perform _push(g.id, null, false, true, ttl, what, '#/g/' || g.slug || '/chat');
  else
    foreach sid in array ids loop
      perform _push(g.id, sid, false, false, ttl, what, '#/g/' || g.slug || '/chat');
    end loop;
  end if;
  return json_build_object('ok', true, 'sent', cardinality(ids));
end $$;

revoke all on function ann_file_begin(text, text, text, bigint, text), ann_send(text, text, uuid, text[], text, int) from public;
grant execute on function ann_file_begin(text, text, text, bigint, text), ann_send(text, text, uuid, text[], text, int) to anon, authenticated;
