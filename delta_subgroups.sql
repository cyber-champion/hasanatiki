-- Подгруппы, их состав и сезонные баллы хранятся в данных группы.
set local lock_timeout = '8s';
alter table public.homework
  add column if not exists subgroup_id text,
  add column if not exists subgroup_label text,
  add column if not exists author_label text;

create or replace function public._homework_teacher_label(p_name text) returns text
language sql immutable set search_path = '' as $$
  select case when btrim(p_name) ~* '^Амина([[:space:]]|$)' then 'Амина апа' else nullif(btrim(p_name), '') end
$$;
create or replace function public._homework_author(p_teacher uuid, p_label text) returns text
language sql stable set search_path = '' as $$
  select coalesce(p_label, (select public._homework_teacher_label(t.name) from public.teachers t where t.id = p_teacher), 'Учитель')
$$;

create or replace function public._subgroup_data_for(p_data jsonb, p_student text) returns jsonb
language sql stable set search_path = '' as $$
  select case when jsonb_typeof(p_data->'subgroups') = 'array' then
    p_data || jsonb_build_object('subgroupMode', jsonb_array_length(p_data->'subgroups') > 0,
      'subgroups', coalesce((select jsonb_agg(cohort.value order by cohort.ordinality)
                               from jsonb_array_elements(p_data->'subgroups') with ordinality cohort
                              where (cohort.value->'students') ? p_student), '[]'::jsonb))
  else p_data end
$$;
create or replace function public._subgroup_add_score(p_data jsonb, p_subgroup text, p_student text, p_points numeric)
returns jsonb language plpgsql immutable set search_path = '' as $$
declare pos integer; cohort jsonb; scores jsonb; completed jsonb;
begin
  if p_subgroup is null or jsonb_typeof(p_data->'subgroups') is distinct from 'array' then return p_data; end if;
  select item.ordinality::integer - 1, item.value into pos, cohort
    from jsonb_array_elements(p_data->'subgroups') with ordinality item
   where item.value->>'id' = p_subgroup limit 1;
  if pos is null then return p_data; end if;
  scores := case when jsonb_typeof(cohort->'scores') = 'object' then cohort->'scores' else '{}'::jsonb end;
  scores := scores || jsonb_build_object(p_student, coalesce((scores->>p_student)::numeric, 0) + p_points);
  completed := case when jsonb_typeof(cohort->'done') = 'object' then cohort->'done' else '{}'::jsonb end;
  return jsonb_set(p_data, array['subgroups', pos::text],
                   cohort || jsonb_build_object('scores', scores, 'done', completed || jsonb_build_object(p_student, true)));
end $$;

revoke all on function public._homework_teacher_label(text), public._homework_author(uuid, text),
  public._subgroup_data_for(jsonb, text), public._subgroup_add_score(jsonb, text, text, numeric)
  from public, anon, authenticated;

create or replace function public.hw_save_subgroup(p_token text, p_slug text, p_id uuid, p_title text, p_body text, p_due date, p_points integer, p_sura text, p_listen integer, p_to text[], p_subgroup text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare t teachers; g groups; ttl text := btrim(coalesce(p_title, '')); pts int := greatest(0, least(50, coalesce(p_points, 0))); hid uuid;
        sr text := nullif(left(btrim(coalesce(p_sura, '')), 60), '');
        ls int := case when coalesce(p_listen, 0) > 0 then least(p_listen, 500) end;
        ids text[]; one text; previous homework; cohort jsonb; subgroup text; cohort_label text;
begin
  t := _who(p_token);
  select * into g from groups where slug = lower(btrim(p_slug)) for update;
  if not found then raise exception 'not_found'; end if;
  if not _can(t, g.id) then raise exception 'forbidden'; end if;
  if ttl = '' or length(ttl) > 120 then raise exception 'bad_name'; end if;
  if length(coalesce(p_body, '')) > 4000 then raise exception 'too_large'; end if;
  if p_id is not null then
    select * into previous from homework where id = p_id and group_id = g.id for update;
    if not found then raise exception 'not_found'; end if;
  end if;
  subgroup := case when p_subgroup is null then previous.subgroup_id else nullif(btrim(p_subgroup), '') end;
  if subgroup is distinct from previous.subgroup_id and previous.id is not null
     and exists (select 1 from submissions where homework_id = previous.id) then
    raise exception 'subgroup_has_submissions';
  end if;
  if subgroup is not null and subgroup = previous.subgroup_id then
    ids := previous.to_students;
    cohort_label := previous.subgroup_label;
  elsif subgroup is not null then
    select value into cohort from jsonb_array_elements(
      case when jsonb_typeof(g.data->'subgroups') = 'array' then g.data->'subgroups' else '[]'::jsonb end)
      where value->>'id' = subgroup;
    if cohort is null then raise exception 'subgroup_missing'; end if;
    cohort_label := cohort->>'name';
    select array_agg(distinct e->>'id') into ids from jsonb_array_elements(g.data->'students') e
     where (cohort->'students') ? (e->>'id') and coalesce(e->>'hid', 'false') <> 'true';
    if ids is null then raise exception 'subgroup_empty'; end if;
  elsif p_to is not null and cardinality(p_to) > 0 then
    select array_agg(distinct e->>'id') into ids
      from jsonb_array_elements(case when jsonb_typeof(g.data->'students') = 'array' then g.data->'students' else '[]'::jsonb end) e
     where (e->>'id') = any(p_to) and coalesce(e->>'hid', 'false') <> 'true';
    if ids is null then raise exception 'no_student'; end if;
  end if;
  if p_id is null then
    insert into homework(group_id, title, body, due, points, created_by, sura, listen, to_students, subgroup_id, subgroup_label, author_label)
    values (g.id, ttl, coalesce(p_body, ''), p_due, pts, t.id, sr, ls, ids, subgroup, cohort_label, _homework_teacher_label(t.name)) returning id into hid;
    if ids is null then
      perform _push(g.id, null, false, true, 'Новое задание 📚', ttl, '#/g/' || g.slug || '/hw');
    else
      foreach one in array ids loop
        perform _push(g.id, one, false, false, 'Новое задание 📚', ttl, '#/g/' || g.slug || '/hw');
      end loop;
    end if;
  else
    update homework set title = ttl, body = coalesce(p_body, ''), due = p_due, points = pts, sura = sr, listen = ls, to_students = ids,
           subgroup_id = subgroup, subgroup_label = cohort_label
     where id = p_id and group_id = g.id returning id into hid;
    if hid is null then raise exception 'not_found'; end if;
  end if;
  return json_build_object('id', hid);
end $function$;

CREATE OR REPLACE FUNCTION public.hw_save(p_token text, p_slug text, p_id uuid, p_title text, p_body text, p_due date, p_points integer, p_sura text DEFAULT NULL::text, p_listen integer DEFAULT NULL::integer, p_to text[] DEFAULT NULL::text[])
 RETURNS json
 LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  select public.hw_save_subgroup(p_token, p_slug, p_id, p_title, p_body, p_due, p_points, p_sura, p_listen, p_to, null)
$$;
revoke all on function public.hw_save_subgroup(text, text, uuid, text, text, date, integer, text, integer, text[], text) from public;
grant execute on function public.hw_save_subgroup(text, text, uuid, text, text, date, integer, text, integer, text[], text) to anon, authenticated;

CREATE OR REPLACE FUNCTION public.hw_review(p_token text, p_slug text, p_homework uuid, p_student text, p_accept boolean, p_note text, p_points integer)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare t teachers; g groups; h homework; s submissions; pts int; idx int; st jsonb; d jsonb; entry jsonb; ver int;
        nt text := left(btrim(coalesce(p_note, '')), 500);
begin
  t := _who(p_token);
  select * into g from groups where slug = lower(btrim(coalesce(p_slug, ''))) for update;
  if not found then raise exception 'not_found'; end if;
  if not _can(t, g.id) then raise exception 'forbidden'; end if;
  select * into h from homework where id = p_homework and group_id = g.id;
  if not found or (h.to_students is not null and not (p_student = any(h.to_students))) then raise exception 'not_found'; end if;
  if not _student_ok(g, p_student) then raise exception 'no_student'; end if;
  select * into s from submissions where homework_id = h.id and student_id = p_student for update;
  if found and s.status = 'accepted' then return json_build_object('ok', true, 'changed', false); end if;
  if not coalesce(p_accept, false) then
    if s.homework_id is null then raise exception 'not_found'; end if;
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
  if h.subgroup_id is not null then
    d := _subgroup_add_score(d, h.subgroup_id, p_student, pts);
  end if;
  if pts > 0 then
    st := st || jsonb_build_object('x',  coalesce((st->>'x')::numeric, 0) + pts,
                                   'xp', coalesce((st->>'xp')::numeric, 0) + pts);
    entry := jsonb_build_object('id', encode(extensions.gen_random_bytes(6), 'hex'), 's', p_student, 't', 'x', 'v', pts,
                                'g', encode(extensions.gen_random_bytes(6), 'hex'), 'note', left('ДЗ: ' || h.title, 80),
                                'd', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
    if h.subgroup_id is not null then
      entry := entry || jsonb_build_object('sg', h.subgroup_id);
    end if;
    d := jsonb_set(d, '{log}', jsonb_build_array(entry) || (d->'log'));
  end if;
  if h.sura is not null and not coalesce((st->'sur') ? h.sura, false) then
    st := jsonb_set(st, '{sur}', case when jsonb_typeof(st->'sur') = 'array' then st->'sur' else '[]'::jsonb end || to_jsonb(h.sura));
    entry := jsonb_build_object('id', encode(extensions.gen_random_bytes(6), 'hex'), 's', p_student, 't', 's', 'v', 1,
                                'g', encode(extensions.gen_random_bytes(6), 'hex'), 'note', h.sura,
                                'd', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'));
    d := jsonb_set(d, '{log}', jsonb_build_array(entry) || (d->'log'));
  end if;
  if st is distinct from g.data->'students'->idx or d is distinct from g.data then
    d := jsonb_set(d, array['students', idx::text], st);
    update groups set data = d, version = version + 1, updated_at = now(), updated_by = t.id where id = g.id returning version into ver;
  end if;
  perform _push(g.id, p_student, false, false, 'Задание принято ✅', h.title || case when pts > 0 then ' · +' || pts else '' end, '#/g/' || g.slug || '/hw');
  return json_build_object('ok', true, 'changed', true, 'points', pts, 'version', ver);
end $function$;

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
           h.subgroup_id, h.subgroup_label, _homework_author(h.created_by, h.author_label) as author_label,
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
end $function$;

CREATE OR REPLACE FUNCTION public.group_get(p_slug text, p_token text DEFAULT NULL::text, p_stoken text DEFAULT NULL::text, p_ptoken text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare g groups; v jsonb;
begin
  select * into g from groups where slug = lower(trim(p_slug));
  if not found then raise exception 'not_found'; end if;
  v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then
    return json_build_object('slug', g.slug, 'name', g.name, 'closed', true, 'students',
      (select coalesce(json_agg(json_build_object('id', e->>'id', 'name', e->>'name') order by e->>'name'), '[]'::json)
         from jsonb_array_elements(case when jsonb_typeof(g.data->'students') = 'array' then g.data->'students' else '[]'::jsonb end) e
        where coalesce(e->>'hid', 'false') <> 'true'));
  end if;
  return json_build_object('slug', g.slug, 'name', g.name, 'version', g.version, 'data', case when v ? 't' then g.data else _subgroup_data_for(g.data, coalesce(v->>'s', v->>'p')) end, 'updated_at', g.updated_at, 'viewer', v);
end $function$;

CREATE OR REPLACE FUNCTION public.parent_view(p_ptoken text)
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
  if not _student_ok(g, p.student_id) then raise exception 'pauth'; end if;
  return json_build_object('slug', g.slug, 'name', g.name, 'student_id', p.student_id, 'data', _subgroup_data_for(g.data, p.student_id),
    'unread', _msg_unread(g.id, 'p:' || p.student_id, 's'),
    'img', (select img from student_avatars where group_id = g.id and student_id = p.student_id),
    'act', (select json_build_object(
              'v7', coalesce(sum(visits) filter (where day > _today() - 7), 0), 's7', coalesce(sum(secs) filter (where day > _today() - 7), 0),
              'd7', count(*) filter (where day > _today() - 7 and (visits > 0 or secs > 0)),
              'last', max(last_at)) from student_activity where group_id = g.id and student_id = p.student_id),
    'les', (select json_build_object('n', count(*) filter (where best_stars > 0), 'stars', coalesce(sum(best_stars), 0))
              from lesson_progress where group_id = g.id and student_id = p.student_id),
    'hw', (select coalesce(json_agg(json_build_object('title', h.title, 'due', h.due, 'points', h.points, 'created_at', h.created_at,
                    'status', s.status, 'teacher_note', s.teacher_note, 'got', s.points,
                    'author_label', _homework_author(h.created_by, h.author_label), 'subgroup_label', h.subgroup_label) order by h.created_at desc), '[]'::json)
             from (select * from homework where group_id = g.id and (to_students is null or p.student_id = any(to_students)) order by created_at desc limit 15) h
             left join submissions s on s.homework_id = h.id and s.student_id = p.student_id));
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
      'created_at', h.created_at, 'author_label', _homework_author(h.created_by, h.author_label), 'subgroup_label', h.subgroup_label,
      'status', s.status, 'teacher_note', s.teacher_note, 'teacher_voice', s.teacher_voice, 'got', s.points
    ) order by h.created_at desc, h.id), '[]'::json)
    from (select * from homework where group_id = p.group_id and (to_students is null or p.student_id = any(to_students)) order by created_at desc, id limit 20) h
    left join submissions s on s.homework_id = h.id and s.student_id = p.student_id
  );
end $function$;

create or replace function hw_submit(p_slug text, p_stoken text, p_homework uuid, p_note text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare g groups; a jsonb; sid text; nt text := left(btrim(coalesce(p_note, '')), 1000); was text;
begin
  g := _g(p_slug); a := _actor(g, null, p_stoken); sid := a->>'s';
  -- Удерживаем только строку задания, пока сохраняем ответ. Состав нельзя сменить одновременно со сдачей.
  perform 1 from homework where id = p_homework and group_id = g.id
    and (to_students is null or sid = any(to_students)) for share;
  if not found then raise exception 'not_found'; end if;
  if exists (select 1 from submissions where homework_id = p_homework and student_id = sid and status = 'accepted') then raise exception 'accepted'; end if;
  if nt = '' and not exists (select 1 from hw_files where homework_id = p_homework and student_id = sid and ready and review_homework_id is null) then raise exception 'empty'; end if;
  select status into was from submissions where homework_id = p_homework and student_id = sid;
  insert into submissions(homework_id, student_id, note, status) values (p_homework, sid, nt, 'sent')
  on conflict (homework_id, student_id) do update set note = excluded.note, status = 'sent', updated_at = now();
  perform _push(g.id, null, true, false, case when was = 'returned' then 'Задание исправлено и сдано снова' else 'Задание на проверку' end, _sname(g, sid) || ': ' || (select title from homework where id = p_homework), '#/g/' || g.slug || '/hw');
  return json_build_object('ok', true);
end $$;
