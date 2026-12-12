-- Group membership decides where an assignment lives. The teacher who issued
-- it owns the notification queue while a teacher of that group can help review.
create or replace function hasanatiki_private.homework_checker(p_group uuid, p_creator uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select t.id from public.teachers t where t.id=p_creator and public._can(t,p_group)
$$;

create or replace function hasanatiki_private.notify_homework_recipients(h public.homework, p_students text[])
returns void language plpgsql security definer set search_path = '' as $$
declare group_slug text; sid text;
begin
  if coalesce(cardinality(p_students),0)=0 then return; end if;
  select slug into strict group_slug from public.groups where id=h.group_id;
  foreach sid in array p_students loop
    perform public._push(h.group_id,sid,false,false,'Новое задание 📚',h.title,'#/g/'||group_slug||'/hw');
  end loop;
  insert into public.push_queue(group_id,to_parents,parent_students,title,body,url)
    values(h.group_id,true,p_students,'Новое задание у ребёнка 📚',
      left(public._homework_author(h.created_by,h.author_label)||' · '||h.title,180),'#/parent/hw/'||h.id);
end $$;

create or replace function public.hw_save_subgroup(
  p_token text,p_slug text,p_id uuid,p_title text,p_body text,p_due date,p_points integer,p_sura text,
  p_listen integer,p_to text[],p_subgroup text
) returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  t teachers := _who(p_token);
  g groups;
  ttl text := btrim(coalesce(p_title,''));
  pts int := greatest(0,least(50,coalesce(p_points,0)));
  sr text := nullif(left(btrim(coalesce(p_sura,'')),60),'');
  ls int := case when coalesce(p_listen,0)>0 then least(p_listen,500) end;
  ids text[]; current_students text[]; newly_added text[]; sid text;
  previous homework; saved homework; cohort jsonb; subgroup text; cohort_label text;
begin
  select * into g from groups where slug=lower(btrim(p_slug)) for update;
  if not found then raise exception 'not_found'; end if;
  if not _can(t,g.id) then raise exception 'forbidden'; end if;
  if ttl='' or length(ttl)>120 then raise exception 'bad_name'; end if;
  if length(coalesce(p_body,''))>4000 then raise exception 'too_large'; end if;
  if p_id is not null then
    select * into previous from homework where id=p_id and group_id=g.id for update;
    if not found then raise exception 'not_found'; end if;
  end if;
  select coalesce(array_agg(distinct e->>'id'),'{}') into current_students
    from jsonb_array_elements(coalesce(g.data->'students','[]')) e
    where _student_ok(g,e->>'id');
  subgroup:=case when p_subgroup is null then previous.subgroup_id else nullif(btrim(p_subgroup),'') end;
  if subgroup is not null and subgroup=previous.subgroup_id then
    ids:=previous.to_students;
    cohort_label:=previous.subgroup_label;
  elsif subgroup is not null then
    select item into cohort from jsonb_array_elements(coalesce(g.data->'subgroups','[]')) item where item->>'id'=subgroup;
    if cohort is null then raise exception 'subgroup_missing'; end if;
    cohort_label:=cohort->>'name';
    select array_agg(member.id) into ids from unnest(current_students) member(id) where cohort->'students' ? member.id;
    if ids is null then raise exception 'subgroup_empty'; end if;
  elsif p_to is not null then
    if previous.to_students is not null and p_to <@ previous.to_students and previous.to_students <@ p_to then
      ids:=previous.to_students;
    else
      if cardinality(p_to)=0 or not (p_to <@ current_students) then raise exception 'homework_recipients_changed'; end if;
      select array_agg(distinct member.id order by member.id) into ids from unnest(p_to) member(id);
    end if;
  end if;
  if p_id is not null and (subgroup is distinct from previous.subgroup_id or ids is distinct from previous.to_students)
    and (exists(select 1 from submissions where homework_id=p_id)
      or exists(select 1 from hw_files where homework_id=p_id and student_id is not null and ready))
  then raise exception 'homework_recipients_locked'; end if;

  if p_id is null then
    insert into homework(group_id,title,body,due,points,created_by,sura,listen,to_students,subgroup_id,subgroup_label,author_label)
      values(g.id,ttl,coalesce(p_body,''),p_due,pts,t.id,sr,ls,ids,subgroup,cohort_label,_homework_teacher_label(t.name))
      returning * into saved;
    foreach sid in array coalesce(ids,current_students) loop
      perform _push(g.id,sid,false,false,'Новое задание 📚',ttl,'#/g/'||g.slug||'/hw');
    end loop;
  else
    update homework set title=ttl,body=coalesce(p_body,''),due=p_due,points=pts,sura=sr,listen=ls,
      to_students=ids,subgroup_id=subgroup,subgroup_label=cohort_label
      where id=p_id and group_id=g.id returning * into saved;
    if previous.to_students is not null then
      select array_agg(member.id) into newly_added from unnest(current_students) member(id)
        where not (member.id=any(previous.to_students)) and (ids is null or member.id=any(ids));
      perform hasanatiki_private.notify_homework_recipients(saved,newly_added);
    end if;
  end if;
  return json_build_object('id',saved.id);
end $$;

create table if not exists hasanatiki_private.homework_publish_requests (
  group_id uuid not null references public.groups(id) on delete cascade,
  teacher_id uuid not null,
  request_id uuid not null,
  homework_id uuid not null references public.homework(id) on delete cascade,
  primary key(group_id,teacher_id,request_id)
);
revoke all on hasanatiki_private.homework_publish_requests from public,anon,authenticated;

create or replace function public.teacher_publish_homework(
  p_token text,p_slug text,p_request uuid,p_expected text[],p_title text,p_body text,p_due date,p_points integer,
  p_sura text,p_listen integer,p_to text[],p_subgroup text
) returns json language plpgsql security definer set search_path = '' as $$
declare
  teacher public.teachers := public._who(p_token);
  g public.groups := public._g(p_slug);
  cohort jsonb;
  actual text[];
  existing uuid;
  saved json;
begin
  if not public._can(teacher,g.id) then raise exception 'forbidden'; end if;
  if p_request is null then raise exception 'bad_input'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('hw-publish:'||p_request,0));
  select homework_id into existing from hasanatiki_private.homework_publish_requests
    where group_id=g.id and teacher_id=teacher.id and request_id=p_request;
  if existing is not null then return json_build_object('id',existing); end if;

  select * into strict g from public.groups scope where scope.id=g.id for update;
  if not public._can(teacher,g.id) then raise exception 'forbidden'; end if;
  if nullif(p_subgroup,'') is not null then
    if p_to is not null then raise exception 'bad_input'; end if;
    select c into cohort from jsonb_array_elements(coalesce(g.data->'subgroups','[]')) c where c->>'id'=p_subgroup;
    if cohort is null then raise exception 'subgroup_missing'; end if;
  end if;
  select array_agg(distinct e->>'id') into actual from jsonb_array_elements(coalesce(g.data->'students','[]')) e
  where public._student_ok(g,e->>'id') and (cohort is null or cohort->'students' ? (e->>'id'))
    and (p_to is null or e->>'id'=any(p_to));
  if actual is null or p_expected is null or not (actual <@ p_expected and p_expected <@ actual) then
    raise exception 'homework_recipients_changed';
  end if;
  saved:=public.hw_save_subgroup(p_token,p_slug,null,p_title,p_body,p_due,p_points,p_sura,p_listen,p_to,p_subgroup);
  insert into hasanatiki_private.homework_publish_requests(group_id,teacher_id,request_id,homework_id)
    values(g.id,teacher.id,p_request,(saved->>'id')::uuid);
  return saved;
end $$;

create or replace function public.hw_submit(p_slug text,p_stoken text,p_homework uuid,p_note text)
returns json language plpgsql security definer set search_path = public, extensions as $$
declare
  g groups := _g(p_slug);
  sid text := _actor(g,null,p_stoken)->>'s';
  nt text := left(btrim(coalesce(p_note,'')),1000);
  h homework;
  previous submissions;
  checker uuid;
  message text;
begin
  if sid is null then raise exception 'sauth'; end if;
  select * into h from homework where id=p_homework and group_id=g.id
    and (to_students is null or sid=any(to_students)) for share;
  if not found then raise exception 'not_found'; end if;
  perform pg_advisory_xact_lock(hashtextextended('hw-submit:'||p_homework||':'||sid,0));
  select * into previous from submissions where homework_id=h.id and student_id=sid for update;
  if previous.status='accepted' then raise exception 'accepted'; end if;
  if nt='' and not exists(select 1 from hw_files where homework_id=h.id and student_id=sid and ready and review_homework_id is null) then
    raise exception 'empty';
  end if;
  if previous.status='sent' and previous.note is not distinct from nt and not exists(
    select 1 from hw_files where homework_id=h.id and student_id=sid and ready
      and review_homework_id is null and created_at>previous.updated_at
  ) then return json_build_object('ok',true,'changed',false); end if;

  insert into submissions(homework_id,student_id,note,status) values(h.id,sid,nt,'sent')
    on conflict(homework_id,student_id) do update set note=excluded.note,status='sent',updated_at=now();
  checker:=hasanatiki_private.homework_checker(g.id,h.created_by);
  message:=case when previous.status='returned' then 'Задание исправлено и сдано снова' else 'Задание на проверку' end;
  insert into push_queue(group_id,teacher_id,to_teachers,title,body,url)
    values(g.id,checker,checker is null,message,_sname(g,sid)||': '||h.title,'#/g/'||g.slug||'/hw');
  return json_build_object('ok',true,'changed',true);
end $$;

create or replace function hasanatiki_private.notify_homework_review(
  h public.homework, p_student text, p_title text, p_body text
) returns void language sql security definer set search_path = '' as $$
  insert into public.push_queue(group_id,to_parents,parent_students,title,body,url)
    values(h.group_id,true,array[p_student],p_title,p_body,'#/parent/hw/'||h.id)
$$;

do $extend_homework$
declare source text; patched text;
begin
  select pg_get_functiondef('public.hw_list(text,text,text,text)'::regprocedure) into source;
  if position('hasanatiki_private.homework_checker' in source)=0 then
    patched:=replace(source,'case when tid is not null then h.to_students end as to_students,',
      'case when tid is not null then h.to_students end as to_students,' || E'\n           ' ||
      'case when tid is not null then coalesce(hasanatiki_private.homework_checker(g.id,h.created_by)=tid::uuid,true) end as my_review,' ||
      E'\n           ' || 'case when hasanatiki_private.homework_checker(g.id,h.created_by) is not null then _homework_author(h.created_by,h.author_label) end as reviewer_label,');
    if patched=source then raise exception 'Cannot install homework reviewer label'; end if;
    execute patched;
  end if;
  select pg_get_functiondef('public.hw_review(text,text,uuid,text,boolean,text,integer)'::regprocedure) into source;
  if position('hasanatiki_private.notify_homework_review' in source)=0 then
    patched:=replace(source,
      '    return json_build_object(''ok'', true, ''changed'', true);',
      '    perform hasanatiki_private.notify_homework_review(h,p_student,''Задание вернули на доработку'',h.title);' || E'\n' ||
      '    return json_build_object(''ok'', true, ''changed'', true);');
    if patched=source then raise exception 'Cannot notify parents about returned work'; end if;
    source:=patched;
    patched:=replace(source,'  return json_build_object(''ok'', true, ''changed'', true, ''points'', pts, ''version'', ver);',
      '  perform hasanatiki_private.notify_homework_review(h,p_student,''Задание принято ✅'',h.title);' || E'\n' ||
      '  return json_build_object(''ok'', true, ''changed'', true, ''points'', pts, ''version'', ver);');
    if patched=source then raise exception 'Cannot notify parents about accepted work'; end if;
    execute patched;
  end if;
end $extend_homework$;

revoke all on function public.teacher_publish_homework(text,text,uuid,text[],text,text,date,integer,text,integer,text[],text)
  from public,anon,authenticated;
grant execute on function public.teacher_publish_homework(text,text,uuid,text[],text,text,date,integer,text,integer,text[],text)
  to anon,authenticated;
