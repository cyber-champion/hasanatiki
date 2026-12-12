-- Уведомления общим ученикам (один профиль в двух группах), 2026-12-12.
-- Push-подписка устройства привязана к одной группе. Раньше задание из второй группы
-- не доходило до телефона ребёнка и родителя, если уведомления включали во «второй» группе.
-- Теперь адресное уведомление ученику (задание, проверка, сообщение) и уведомление родителю
-- доходят и на подписку, сделанную в парной группе. Ссылка в уведомлении ведёт в группу задания.
-- Безопасно запускать повторно.
do $shared_push$
declare src text; patched text;
begin
  src := pg_get_functiondef('public.push_take(text)'::regprocedure);
  if position('shared_peer' in src) = 0 then
    patched := replace(src,
      'or (q.student_id is not null and not q.to_group and s.group_id = q.group_id and s.student_id = q.student_id)',
      'or (q.student_id is not null and not q.to_group and s.student_id = q.student_id and (s.group_id = q.group_id or s.group_id = hasanatiki_private.shared_peer(q.group_id, q.student_id)))');
    if patched = src then raise exception 'push_take: не найден фрагмент для ученика'; end if;
    execute patched;
  end if;
end $shared_push$;

create or replace function public._homework_parent_target(p_group uuid, p_token_hashes text[], p_students text[])
returns boolean language sql stable set search_path to '' as $$
  select exists (
    select 1 from public.parent_sessions p join public.groups g on g.id = p_group
     where p.token_hash = any(p_token_hashes) and p.expires_at > now()
       and (p.group_id = p_group or p.group_id = hasanatiki_private.shared_peer(p_group, p.student_id))
       and (p_students is null or p.student_id = any(p_students))
       and public._student_ok(g, p.student_id))
$$;
