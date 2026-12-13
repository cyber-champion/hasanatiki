alter table public.ann_sched add column if not exists include_parents boolean not null default false;

create or replace function hasanatiki_private.ann_deliver_parents(
  g public.groups, p_teacher uuid, p_body text, p_file uuid, p_dur integer, p_students text[]
) returns void
language plpgsql security definer set search_path = '' as $function$
declare ids text[];
begin
  select array_agg(distinct e->>'id') into ids
  from jsonb_array_elements(coalesce(g.data->'students','[]'::jsonb)) e
  where coalesce(e->>'hid','false') <> 'true' and nullif(e->>'id','') is not null
    and (coalesce(cardinality(p_students),0)=0 or e->>'id'=any(p_students));
  if ids is null then return; end if;

  insert into public.messages(group_id,student_id,by_teacher,teacher_id,body,file_id,dur,ann)
  select g.id,'p:'||id,true,p_teacher,p_body,p_file,p_dur,true from unnest(ids) as targets(id);

  if exists(select 1 from public.push_config) then
    insert into public.push_queue(group_id,to_parents,parent_students,title,body,url)
    values(g.id,true,ids,'Объявление · '||left(g.name,60),
           left(coalesce(nullif(p_body,''),case when p_dur is not null then 'Голосовое объявление' else 'Фото' end),160),
           '#/parent');
  end if;
end $function$;
revoke all on function hasanatiki_private.ann_deliver_parents(public.groups,uuid,text,uuid,integer,text[]) from public,anon,authenticated;

create or replace function public.ann_send_audience(
  p_slug text, p_body text, p_file uuid, p_students text[], p_token text, p_dur integer, p_parents boolean
) returns json
language plpgsql security definer set search_path = '' as $function$
declare result json; classroom public.groups; teacher public.teachers;
begin
  result:=public.ann_send(p_slug,p_body,p_file,p_students,p_token,p_dur);
  if p_parents then
    classroom:=public._g(p_slug);
    teacher:=public._who(p_token);
    if public._can(teacher,classroom.id) is not true then raise exception 'forbidden'; end if;
    perform hasanatiki_private.ann_deliver_parents(classroom,teacher.id,left(btrim(coalesce(p_body,'')),2000),p_file,p_dur,p_students);
  end if;
  return result;
end $function$;
revoke all on function public.ann_send_audience(text,text,uuid,text[],text,integer,boolean) from public,anon,authenticated;
grant execute on function public.ann_send_audience(text,text,uuid,text[],text,integer,boolean) to anon,authenticated;

CREATE OR REPLACE FUNCTION public._ann_run_due(p_group uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare r ann_sched; g groups; n int := 0;
begin
  for r in select * from ann_sched
            where sent_at is null and not canceled and send_at <= now()
              and (p_group is null or group_id = p_group)
            order by send_at limit 50 for update skip locked
  loop
    begin
      select * into g from groups where id = r.group_id;
      perform _ann_deliver(g, r.teacher_id, r.body, r.file_id, r.dur, r.students);
      if r.include_parents then perform hasanatiki_private.ann_deliver_parents(g, r.teacher_id, r.body, r.file_id, r.dur, r.students); end if;
      update ann_sched set sent_at = now() where id = r.id;
      n := n + 1;
    exception when others then
      update ann_sched set sent_at = now(), err = left(sqlerrm, 200) where id = r.id;
    end;
  end loop;
  return n;
end $function$
;

CREATE OR REPLACE FUNCTION public.ann_schedule_audience(p_slug text, p_body text, p_file uuid DEFAULT NULL::uuid, p_students text[] DEFAULT NULL::text[], p_token text DEFAULT NULL::text, p_dur integer DEFAULT NULL::integer, p_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_parents boolean DEFAULT false)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare g groups; a jsonb; bd text := left(btrim(coalesce(p_body, '')), 2000); id0 uuid;
begin
  g := _g(p_slug); a := _actor(g, p_token, null);
  if a->>'t' is null then raise exception 'forbidden'; end if;
  if bd = '' and p_file is null then raise exception 'empty'; end if;
  if p_at is null or p_at < now() - interval '1 minute' or p_at > now() + interval '400 days' then raise exception 'bad_time'; end if;
  if p_file is not null and not exists (select 1 from hw_files where id = p_file and group_id = g.id and student_id is null
                                         and by_teacher and homework_id is null and ready) then raise exception 'not_found'; end if;
  if (select count(*) from ann_sched where group_id = g.id and sent_at is null and not canceled) >= 50 then raise exception 'slow'; end if;
  insert into ann_sched(group_id, teacher_id, body, file_id, dur, students, send_at, include_parents)
  values (g.id, (a->>'t')::uuid, bd, p_file, p_dur, case when p_students is null or cardinality(p_students) = 0 then null else p_students end, p_at, coalesce(p_parents,false))
  returning id into id0;
  perform _ann_run_due(g.id);
  return json_build_object('ok', true, 'id', id0);
end $function$
;
revoke all on function public.ann_schedule_audience(text,text,uuid,text[],text,integer,timestamptz,boolean) from public,anon,authenticated;
grant execute on function public.ann_schedule_audience(text,text,uuid,text[],text,integer,timestamptz,boolean) to anon,authenticated;

CREATE OR REPLACE FUNCTION public.ann_sched_list(p_slug text, p_token text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare g groups; a jsonb;
begin
  g := _g(p_slug); a := _actor(g, p_token, null);
  if a->>'t' is null then raise exception 'forbidden'; end if;
  perform _ann_run_due(g.id);
  return coalesce((select json_agg(json_build_object('id', s.id, 'body', left(s.body, 160), 'at', s.send_at, 'file', s.file_id is not null,
                      'voice', s.dur is not null, 'parents', s.include_parents, 'n', case when s.students is null then null else cardinality(s.students) end) order by s.send_at)
                     from ann_sched s where s.group_id = g.id and s.sent_at is null and not s.canceled), '[]'::json);
end $function$
;
