-- Для адресного ДЗ записываем один push с массивом получателей.
-- Родитель, у которого двое адресатов, получает одно уведомление.
set local lock_timeout = '8s';
alter table public.push_queue add column if not exists parent_students text[];

create or replace function public._homework_parent_target(p_group uuid, p_token_hashes text[], p_students text[])
returns boolean language sql stable set search_path = '' as $$
  select exists (
    select 1 from public.parent_sessions p
      join public.groups g on g.id = p.group_id
     where p.group_id = p_group
       and p.token_hash = any(p_token_hashes)
       and p.expires_at > now()
       and (p_students is null or p.student_id = any(p_students))
       and public._student_ok(g, p.student_id)
  )
$$;

revoke all on function public._homework_parent_target(uuid, text[], text[]) from public, anon, authenticated;

create or replace function public._push_parent_homework() returns trigger
language plpgsql security definer set search_path = '' as $$
declare label text;
begin
  label := public._homework_author(new.created_by, new.author_label);
  insert into public.push_queue(group_id, to_parents, parent_students, title, body, url)
  values (new.group_id, true, new.to_students, 'Новое задание у ребёнка 📚',
          left(label || ' · ' || new.title, 180), '#/parent/hw/' || new.id);
  return new;
end $$;

-- Обновляем только выбор родителей в действующей функции отправки.
do $routing$
declare definition text; source text;
  original text := $old$     or (q.to_parents and exists (
           select 1 from parent_sessions p join groups g on g.id = p.group_id
            where p.group_id = q.group_id and p.token_hash = any(s.parent_token_hashes)
              and p.expires_at > now() and _student_ok(g, p.student_id)))$old$;
  targeted text := $new$     or (q.to_parents and _homework_parent_target(q.group_id, s.parent_token_hashes, q.parent_students))$new$;
begin
  definition := pg_get_functiondef('public.push_take(text)'::regprocedure);
  source := replace(definition, chr(13), '');
  if strpos(source, targeted) > 0 then return; end if;
  if strpos(source, original) = 0 then raise exception 'unexpected_parent_push_routing'; end if;
  execute replace(source, original, targeted);
end $routing$;
