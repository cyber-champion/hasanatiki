-- Чат: ученик (и родитель) выбирает, какому учителю пишет (2026-12-12).
-- messages.to_teacher: адресат; уведомление получает только он. NULL — как раньше, всем учителям группы.
-- Безопасно запускать повторно.
alter table public.messages add column if not exists to_teacher uuid references public.teachers(id) on delete set null;

-- учителя группы для выбора в чате (подпись как в заданиях)
create or replace function public.chat_teachers(p_slug text) returns json
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(json_agg(json_build_object('id', t.id, 'name', coalesce(_homework_teacher_label(t.name), t.name)) order by t.name), '[]'::json)
    from teacher_groups tg join teachers t on t.id = tg.teacher_id
   where tg.group_id = (_g(p_slug)).id
$$;
grant execute on function public.chat_teachers(text) to anon, authenticated;

create or replace function public._push_to(p_teacher uuid, p_group uuid, p_title text, p_body text, p_url text) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if p_teacher is null then perform _push(p_group, null, true, false, p_title, p_body, p_url);
  else insert into push_queue(group_id, teacher_id, to_teachers, title, body, url) values (p_group, p_teacher, false, p_title, p_body, p_url);
  end if;
end $$;
revoke all on function public._push_to(uuid, uuid, text, text, text) from public, anon, authenticated;

do $chat_to$
declare src text; p text; arg text;
begin
  -- msg_send: новый параметр p_to
  if to_regprocedure('public.msg_send(text,text,text,uuid,integer,text,text,text,text,uuid)') is null then
    src := pg_get_functiondef('public.msg_send(text,text,text,uuid,integer,text,text,text,text)'::regprocedure);
    p := regexp_replace(src, 'p_ptoken text DEFAULT NULL::text\)', 'p_ptoken text DEFAULT NULL::text, p_to uuid DEFAULT NULL::uuid)');
    p := replace(p, 'by_teacher, teacher_id, body, file_id, dur, sura)', 'by_teacher, teacher_id, to_teacher, body, file_id, dur, sura)');
    p := replace(p, '(v->>''t'')::uuid, bd, p_file,', '(v->>''t'')::uuid, case when not byt and exists (select 1 from teacher_groups where teacher_id = p_to and group_id = g.id) then p_to end, bd, p_file,');
    p := replace(p, 'perform _push(g.id, null, true, false, ', 'perform _push_to(m.to_teacher, g.id, ');
    if p = src or position('_push_to' in p) = 0 or position('then p_to end, bd' in p) = 0 then raise exception 'msg_send: шаблон не совпал'; end if;
    drop function public.msg_send(text,text,text,uuid,integer,text,text,text,text);
    execute p;
    grant execute on function public.msg_send(text,text,text,uuid,integer,text,text,text,text,uuid) to anon, authenticated;
  end if;
  -- _msg_json: поле to (подпись адресата)
  select proargnames[1] into arg from pg_proc where proname = '_msg_json' and pronamespace = 'public'::regnamespace;
  src := pg_get_functiondef((select oid from pg_proc where proname = '_msg_json' and pronamespace = 'public'::regnamespace));
  if position('''to'',' in src) = 0 then
    p := regexp_replace(src, 'json_build_object\(', format('json_build_object(''to'', (select coalesce(_homework_teacher_label(tt.name), tt.name) from teachers tt where tt.id = %s.to_teacher), ', arg));
    if p = src then raise exception '_msg_json: шаблон не совпал'; end if;
    execute p;
  end if;
end $chat_to$;

-- Зульфат (zulfat, админ) — учитель «Медресе», чтобы его можно было выбрать в чате
insert into teacher_groups(teacher_id, group_id)
select t.id, g.id from teachers t, groups g where t.login = 'zulfat' and g.slug = '7hbdxa'
  and not exists (select 1 from teacher_groups x where x.teacher_id = t.id and x.group_id = g.id);
select chat_teachers('7hbdxa') teachers;

-- 2026-12-12, вторая часть (ПРИМЕНЕНО): учителя в чате — по подгруппам ученика.
-- У подгруппы поле teacher (id учителя). «Медресе»: Суббота → Амина, Воскресенье → Зульфат.
-- chat_teachers(p_slug, p_student): учителя подгрупп ученика; если у подгрупп группы учителя не заданы — все учителя группы.
-- (полный текст функции применён через SQL Editor, см. ЖУРНАЛ.md 2026-12-12)
