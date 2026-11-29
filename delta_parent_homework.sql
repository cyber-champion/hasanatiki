-- Домашние задания в колокольчике и push родительского кабинета.
alter table public.push_subs add column if not exists parent_token_hashes text[] not null default '{}';
alter table public.push_queue add column if not exists to_parents boolean not null default false;

create or replace function public.parent_homework_updates(p_ptoken text) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare p parent_sessions; g groups;
begin
  select * into p from parent_sessions where token_hash = _hash(p_ptoken) and expires_at > now();
  if not found then raise exception 'pauth'; end if;
  select * into g from groups where id = p.group_id;
  if _student_ok(g, p.student_id) is not true then raise exception 'pauth'; end if;
  return (
    select coalesce(json_agg(json_build_object(
      'id', h.id, 'title', h.title, 'body', h.body, 'due', h.due, 'points', h.points,
      'created_at', h.created_at, 'status', s.status, 'teacher_note', s.teacher_note, 'got', s.points
    ) order by h.created_at desc, h.id), '[]'::json)
    from (select * from homework where group_id = p.group_id order by created_at desc, id limit 20) h
    left join submissions s on s.homework_id = h.id and s.student_id = p.student_id
  );
end $$;

create or replace function public.parent_push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_ptokens text[]) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare hashes text[];
begin
  if coalesce(p_endpoint, '') !~ '^https://' or length(p_endpoint) > 1000
     or length(coalesce(p_p256dh, '')) not between 40 and 200
     or length(coalesce(p_auth, '')) not between 8 and 100
     or coalesce(cardinality(p_ptokens), 0) not between 1 and 25 then raise exception 'bad_input'; end if;
  select array_agg(p.token_hash) into hashes
    from parent_sessions p join groups g on g.id = p.group_id
   where p.token_hash in (select _hash(t) from unnest(p_ptokens) t where t ~ '^[0-9a-f]{48}$')
     and p.expires_at > now() and _student_ok(g, p.student_id);
  if hashes is null then raise exception 'pauth'; end if;
  if (select count(*) from push_subs s where s.parent_token_hashes && hashes and s.endpoint <> p_endpoint) >= 20
  then raise exception 'quota'; end if;
  insert into push_subs(endpoint, p256dh, auth, parent_token_hashes)
  values (p_endpoint, p_p256dh, p_auth, hashes)
  on conflict (endpoint) do update
    set p256dh = excluded.p256dh, auth = excluded.auth, parent_token_hashes = excluded.parent_token_hashes;
  return json_build_object('ok', true, 'as', 'parent');
end $$;

create or replace function public.parent_push_unsubscribe(p_endpoint text, p_ptokens text[]) returns json
language plpgsql security definer set search_path = public, extensions as $$
begin
  if coalesce(cardinality(p_ptokens), 0) not between 1 and 25 then raise exception 'bad_input'; end if;
  update push_subs s set parent_token_hashes = '{}'
   where s.endpoint = p_endpoint and exists (
     select 1 from parent_sessions p
      where p.expires_at > now() and p.token_hash = any(s.parent_token_hashes)
        and p.token_hash in (select _hash(t) from unnest(p_ptokens) t where t ~ '^[0-9a-f]{48}$')
   );
  return json_build_object('ok', true);
end $$;

create or replace function public._push_parent_homework() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  insert into push_queue(group_id, to_parents, title, body, url)
  values (new.group_id, true, 'Новое задание у ребёнка 📚', new.title, '#/parent/hw/' || new.id);
  return new;
end $$;
drop trigger if exists push_parent_homework on public.homework;
create trigger push_parent_homework after insert on public.homework
for each row execute function public._push_parent_homework();

create or replace function public.push_take(p_secret text) returns json
language plpgsql security definer set search_path = public, extensions as $$
declare out_ json; ids bigint[];
begin
  if not exists (select 1 from push_config where secret_hash = _hash(coalesce(p_secret, '')))
  then raise exception 'forbidden'; end if;
  delete from push_queue where created_at < now() - interval '1 day';
  select array_agg(id) into ids from (select id from push_queue order by id limit 200 for update skip locked) q;
  if ids is null then return '[]'::json; end if;
  select coalesce(json_agg(json_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth,
      'payload', json_build_object('title', q.title, 'body', q.body, 'url', q.url, 'tag', 'h' || q.id))), '[]'::json)
    into out_
  from push_queue q join push_subs s on
        (q.to_group and s.group_id = q.group_id)
     or (q.student_id is not null and not q.to_group and s.group_id = q.group_id and s.student_id = q.student_id)
     or (q.teacher_id is not null and s.teacher_id = q.teacher_id)
     or (q.to_teachers and s.teacher_id is not null and (
           s.teacher_id in (select tg.teacher_id from teacher_groups tg where tg.group_id = q.group_id)
           or s.teacher_id in (select id from teachers where is_admin)))
     or (q.to_parents and exists (
           select 1 from parent_sessions p join groups g on g.id = p.group_id
            where p.group_id = q.group_id and p.token_hash = any(s.parent_token_hashes)
              and p.expires_at > now() and _student_ok(g, p.student_id)))
  where q.id = any(ids);
  delete from push_queue where id = any(ids);
  return out_;
end $$;

revoke all on function public._push_parent_homework() from public, anon, authenticated;
revoke all on function public.parent_homework_updates(text),
  public.parent_push_subscribe(text, text, text, text[]), public.parent_push_unsubscribe(text, text[]) from public;
grant execute on function public.parent_homework_updates(text),
  public.parent_push_subscribe(text, text, text, text[]), public.parent_push_unsubscribe(text, text[]) to anon, authenticated;

notify pgrst, 'reload schema';
