-- Permissions and group membership stay independent of the shared pupil record.
create or replace function hasanatiki_private.shared_group_summary(p_group uuid, p_teacher uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_object_agg(s.student_id, jsonb_build_object(
    'name', peer.name,
    'slug', case when rights.edit then peer.slug end,
    'active', coalesce(public._student_ok(peer,s.student_id),false),
    'subgroups', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', bucket->>'id', 'name', bucket->>'name',
        'member', coalesce(bucket->'students' ? s.student_id,false)
      ) order by pos)
      from jsonb_array_elements(coalesce(peer.data->'subgroups','[]')) with ordinality b(bucket,pos)
      where rights.edit or bucket->'students' ? s.student_id
    ),'[]'::jsonb)
  )), '{}'::jsonb)
  from hasanatiki_private.shared_students s
  join public.groups peer on peer.id=case when s.first_group=p_group then s.second_group else s.first_group end
  join public.teachers teacher on teacher.id=p_teacher
  cross join lateral (select public._can(teacher,peer.id) as edit) rights
  where p_group in (s.first_group,s.second_group) and public._can(teacher,p_group)
$$;

create or replace function public.teacher_link_student(
  p_token text, p_slug text, p_student text, p_target text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  teacher public.teachers := public._who(p_token);
  origin public.groups := public._g(p_slug);
  target public.groups := public._g(p_target);
  pupil jsonb;
  entries jsonb;
  name_key text;
  profile_table text;
  existing_peer uuid;
  different boolean;
begin
  if origin.id=target.id or not public._can(teacher,origin.id) or not public._can(teacher,target.id) then
    raise exception 'forbidden';
  end if;
  perform hasanatiki_private.lock_shared_student(origin.id,p_student);
  perform 1 from public.groups g where g.id in (origin.id,target.id) order by g.id for update;
  select * into strict origin from public.groups g where g.id=origin.id;
  select * into strict target from public.groups g where g.id=target.id;
  if not public._can(teacher,origin.id) or not public._can(teacher,target.id) then raise exception 'forbidden'; end if;
  if public._student_ok(origin,p_student) is not true then raise exception 'no_student'; end if;
  select item into strict pupil from jsonb_array_elements(origin.data->'students') item where item->>'id'=p_student;
  if coalesce(pupil->>'ex','false')='true' then raise exception 'no_student'; end if;

  existing_peer := hasanatiki_private.shared_peer(origin.id,p_student);
  if existing_peer=target.id then return jsonb_build_object('ok',true,'already_linked',true); end if;
  if exists(select 1 from hasanatiki_private.shared_students where student_id=p_student) then raise exception 'shared_pair_exists'; end if;

  name_key:=regexp_replace(lower(pupil->>'name'),'[[:space:].]+','','g');
  entries:=coalesce(target.data->'students','[]')::jsonb;
  if exists(select 1 from jsonb_array_elements(entries) item
    where item->>'id'=p_student or (
      coalesce(item->>'hid','false')='false'
      and coalesce(item->>'ex','false')='false'
      and regexp_replace(lower(item->>'name'),'[[:space:].]+','','g')=name_key
    ))
  then raise exception 'shared_duplicate_name'; end if;

  -- Start a separate score sheet. History and personal progress stay with the pupil.
  pupil:=(pupil - array['hid','ex','fam','city'])||
    jsonb_build_object('n',0,'q',0,'x',0,'f',0,'wk','{}'::jsonb);
  entries:=entries||jsonb_build_array(pupil);
  if length(jsonb_set(target.data,'{students}',entries)::text)>900000 then raise exception 'transfer_too_large'; end if;
  foreach profile_table in array array['student_keys','parent_keys','lesson_progress','wallets','oasis_cities','student_avatars','parent_limits'] loop
    execute format('insert into public.%1$I select (jsonb_populate_record(null::public.%1$I,
        to_jsonb(personal)||jsonb_build_object(''group_id'',$2))).*
      from public.%1$I personal where group_id=$1 and student_id=$3 on conflict do nothing',profile_table)
      using origin.id,target.id,p_student;
    execute format('select exists(
      (select to_jsonb(r)-''group_id'' from public.%1$I r where r.group_id=$1 and student_id=$3
        except select to_jsonb(r)-''group_id'' from public.%1$I r where r.group_id=$2 and student_id=$3)
      union all
      (select to_jsonb(r)-''group_id'' from public.%1$I r where r.group_id=$2 and student_id=$3
        except select to_jsonb(r)-''group_id'' from public.%1$I r where r.group_id=$1 and student_id=$3)
    )',profile_table) into different using origin.id,target.id,p_student;
    if different then raise exception 'shared_existing_data'; end if;
  end loop;
  update public.groups set data=jsonb_set(data,'{students}',entries),
    version=version+1,updated_at=now(),updated_by=teacher.id where id=target.id;
  insert into hasanatiki_private.shared_students(student_id,first_group,second_group)
    values(p_student,least(origin.id,target.id),greatest(origin.id,target.id));
  -- The other group's roster did not change, but its teachers need fresh link status.
  update public.groups set version=version+1,updated_at=now(),updated_by=teacher.id where id=origin.id;
  return jsonb_build_object('ok',true,'already_linked',false);
end $$;

create or replace function public.teacher_student_membership(
  p_token text, p_slug text, p_student text, p_enabled boolean, p_subgroup text default null
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  teacher public.teachers := public._who(p_token);
  chosen public.groups := public._g(p_slug);
  peer public.groups;
  peer_id uuid;
  student_pos bigint;
  subgroup_pos bigint;
  member_list jsonb;
  revised jsonb;
begin
  if not public._can(teacher,chosen.id) then raise exception 'forbidden'; end if;
  if p_enabled is null then raise exception 'bad_input'; end if;
  peer_id:=hasanatiki_private.shared_peer(chosen.id,p_student);
  if p_subgroup is null and peer_id is null then raise exception 'shared_link_missing'; end if;
  perform hasanatiki_private.lock_shared_student(chosen.id,p_student);
  perform 1 from public.groups g where g.id=chosen.id or g.id=peer_id order by g.id for update;
  select * into strict chosen from public.groups g where g.id=chosen.id;
  if not public._can(teacher,chosen.id) then raise exception 'forbidden'; end if;
  select pos-1 into student_pos from jsonb_array_elements(chosen.data->'students') with ordinality t(item,pos)
    where item->>'id'=p_student and coalesce(item->>'ex','false')='false';
  if student_pos is null then raise exception 'no_student'; end if;

  if p_subgroup is null then
    select * into strict peer from public.groups g where g.id=peer_id;
    if not p_enabled and public._student_ok(peer,p_student) is not true then raise exception 'shared_last_group'; end if;
    revised:=jsonb_set(chosen.data,array['students',student_pos::text,'hid'],to_jsonb(not p_enabled));
  else
    if public._student_ok(chosen,p_student) is not true then raise exception 'no_student'; end if;
    select pos-1,coalesce(item->'students','[]') into subgroup_pos,member_list
      from jsonb_array_elements(coalesce(chosen.data->'subgroups','[]')) with ordinality t(item,pos)
      where item->>'id'=p_subgroup;
    if subgroup_pos is null then raise exception 'subgroup_missing'; end if;
    if (member_list ? p_student)=p_enabled then return jsonb_build_object('ok',true); end if;
    if p_enabled then member_list:=member_list||to_jsonb(p_student); else member_list:=member_list-p_student; end if;
    revised:=jsonb_set(chosen.data,array['subgroups',subgroup_pos::text,'students'],member_list);
  end if;
  if revised is distinct from chosen.data then
    update public.groups set data=revised,version=version+1,updated_at=now(),updated_by=teacher.id where id=chosen.id;
    if peer_id is not null then
      update public.groups set version=version+1,updated_at=now() where id=peer_id;
    end if;
  end if;
  return jsonb_build_object('ok',true);
end $$;

-- Old clients and group backups must also retain a shared pupil's profile.
create or replace function hasanatiki_private.guard_shared_roster()
returns trigger language plpgsql security definer set search_path = '' as $$
declare change record;
begin
  if new.data->'students' is not distinct from old.data->'students' then return new; end if;
  for change in
    select s.student_id, next.value as pupil, peer.id as peer_id
    from hasanatiki_private.shared_students s
    join public.groups peer on peer.id=case when s.first_group=new.id then s.second_group else s.first_group end
    left join lateral (select value from jsonb_array_elements(coalesce(new.data->'students','[]'))
      where value->>'id'=s.student_id) next on true
    where new.id in (s.first_group,s.second_group)
      and exists(select 1 from jsonb_array_elements(coalesce(old.data->'students','[]')) previous
        where previous->>'id'=s.student_id and coalesce(previous->>'hid','false')='false')
      and (next.value is null or coalesce(next.value->>'hid','false')='true')
  loop
    if change.pupil is null then raise exception 'shared_student_remove'; end if;
    perform 1 from public.groups g where g.id=change.peer_id for no key update;
    if not exists(select 1 from public.groups g where g.id=change.peer_id and public._student_ok(g,change.student_id)) then
      raise exception 'shared_last_group';
    end if;
  end loop;
  if exists(select 1 from hasanatiki_private.shared_students s where new.id in (s.first_group,s.second_group)
    and not exists(select 1 from jsonb_array_elements(coalesce(new.data->'students','[]')) item where item->>'id'=s.student_id))
  then raise exception 'shared_student_remove'; end if;
  return new;
end $$;

create or replace trigger shared_student_keep_profile before update of data on public.groups
for each row execute function hasanatiki_private.guard_shared_roster();

do $extend$
declare source text; patched text;
begin
  select pg_get_functiondef('public.group_get(text,text,text,text)'::regprocedure) into source;
  if position('hasanatiki_private.shared_group_summary' in source)=0 then
    patched:=replace(source,'''updated_at'', g.updated_at, ''viewer'', v);',
      '''updated_at'', g.updated_at, ''viewer'', v, ''shared_profiles'', ' ||
      'case when v ? ''t'' then hasanatiki_private.shared_group_summary(g.id,(v->>''t'')::uuid) end);');
    if patched=source then raise exception 'Cannot add teacher membership summary'; end if;
    execute patched;
  end if;
end $extend$;

revoke all on function public.teacher_link_student(text,text,text,text),
  public.teacher_student_membership(text,text,text,boolean,text) from public, anon, authenticated;
grant execute on function public.teacher_link_student(text,text,text,text),
  public.teacher_student_membership(text,text,text,boolean,text) to anon, authenticated;
