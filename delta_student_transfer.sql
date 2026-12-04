-- A transfer moves a profile atomically. Previous assignments stay private to that pupil.
create table if not exists public.student_group_moves (
  id uuid primary key default gen_random_uuid(),
  student_id text not null,
  from_group uuid not null,
  from_slug text not null,
  to_group uuid not null,
  achievements jsonb not null default '[]'::jsonb,
  moved_at timestamptz not null default now()
);
create index if not exists student_group_moves_destination
  on public.student_group_moves (to_group, student_id);
alter table public.student_group_moves enable row level security;
revoke all on public.student_group_moves from public, anon, authenticated;

create table if not exists public.student_homework_archive (
  group_id uuid not null references public.groups(id) on delete cascade,
  student_id text not null,
  homework_id uuid not null,
  entry jsonb not null,
  primary key (group_id, student_id, homework_id)
);
alter table public.student_homework_archive enable row level security;
revoke all on public.student_homework_archive from public, anon, authenticated;

create or replace function public._wallet(g uuid, sid text) returns public.wallets
language plpgsql security definer set search_path = '' as $$
declare
  owner_group public.groups;
  w public.wallets;
begin
  select * into owner_group from public.groups where id=g for key share;
  if public._student_ok(owner_group,sid) is not true and exists (
    select 1 from public.student_group_moves m where m.from_group=g and m.student_id=sid
  ) then raise exception 'sauth'; end if;
  insert into public.wallets(group_id,student_id) values(g,sid) on conflict do nothing;
  select * into w from public.wallets where group_id=g and student_id=sid for update;
  return w;
end $$;

create or replace function public.student_move_group(
  p_token text, p_from text, p_to text, p_student text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  teacher public.teachers := public._who(p_token);
  source public.groups;
  target public.groups;
  pupil jsonb;
  source_data jsonb;
  target_data jsonb;
  field record;
  from_att jsonb := '{}'::jsonb;
  to_att jsonb := '{}'::jsonb;
  target_log jsonb;
  achievements jsonb;
  season_best int;
begin
  select * into source from public.groups where slug=lower(btrim(p_from));
  select * into target from public.groups where slug=lower(btrim(p_to));
  if source.id is null or target.id is null then raise exception 'not_found'; end if;
  if source.id=target.id or coalesce(p_student,'') !~ '^[a-zA-Z0-9_-]{1,24}$' then raise exception 'bad_input'; end if;
  if not public._can(teacher,source.id) or not public._can(teacher,target.id) then raise exception 'forbidden'; end if;

  -- Lock both groups in the same order before touching their dependent rows.
  perform 1 from public.groups g where g.id in (source.id,target.id) order by g.id for update;
  select * into strict source from public.groups g where g.id=source.id;
  select * into strict target from public.groups g where g.id=target.id;
  if not public._can(teacher,source.id) or not public._can(teacher,target.id) then raise exception 'forbidden'; end if;
  if public._student_ok(target,p_student) is true then
    if public._student_ok(source,p_student) is not true and exists (
      select 1 from public.student_group_moves m
       where m.from_group=source.id and m.to_group=target.id and m.student_id=p_student
    ) then return jsonb_build_object('ok',true,'slug',target.slug); end if;
    raise exception 'student_move_collision';
  end if;
  select e into pupil from jsonb_array_elements(case when jsonb_typeof(source.data->'students')='array' then source.data->'students' else '[]'::jsonb end) e where e->>'id'=p_student;
  if not found then raise exception 'not_found'; end if;

  source_data := jsonb_set(source.data,'{students}',coalesce((
    select jsonb_agg(e) from jsonb_array_elements(source.data->'students') e where e->>'id' is distinct from p_student
  ),'[]'::jsonb));
  target_data := target.data;
  source_data := jsonb_set(source_data,'{log}',coalesce((
    select jsonb_agg(e) from jsonb_array_elements(case when jsonb_typeof(source.data->'log')='array' then source.data->'log' else '[]'::jsonb end) e where e->>'s' is distinct from p_student
  ),'[]'::jsonb));
  select coalesce(jsonb_agg(e order by e->>'d' desc),'[]'::jsonb) into target_log
    from (
      select e from jsonb_array_elements(case when jsonb_typeof(target.data->'log')='array' then target.data->'log' else '[]'::jsonb end) e
      union all
      select e from jsonb_array_elements(case when jsonb_typeof(source.data->'log')='array' then source.data->'log' else '[]'::jsonb end) e where e->>'s'=p_student
    ) logs;
  target_data := jsonb_set(target_data,'{log}',target_log);
  target_data := jsonb_set(target_data,'{logKeep}',to_jsonb(greatest(400,jsonb_array_length(target_log))));

  for field in select * from jsonb_each(case when jsonb_typeof(source.data->'att')='object' then source.data->'att' else '{}'::jsonb end) loop
    if jsonb_typeof(field.value)<>'object' then continue; end if;
    if field.value ? p_student then
      to_att := to_att||jsonb_build_object(field.key,jsonb_build_object(p_student,field.value->p_student));
    end if;
    if field.value-p_student <> '{}'::jsonb then from_att := from_att||jsonb_build_object(field.key,field.value-p_student); end if;
  end loop;
  source_data := jsonb_set(source_data,'{att}',from_att);
  for field in select * from jsonb_each(case when jsonb_typeof(target.data->'att')='object' then target.data->'att' else '{}'::jsonb end) loop
    if jsonb_typeof(field.value)<>'object' then continue; end if;
    to_att := to_att||jsonb_build_object(field.key,field.value||coalesce(to_att->field.key,'{}'::jsonb));
  end loop;
  target_data := jsonb_set(target_data,'{att}',to_att);
  target_data := jsonb_set(target_data,'{attKeep}',to_jsonb(greatest(80,(select count(*) from jsonb_object_keys(to_att)))));

  select coalesce(jsonb_agg(result),'[]'::jsonb) into achievements from (
    select jsonb_build_object('kind','season','group_name',source.name,'name',h->>'name','at',h->>'end',
      'place',w.pos,'points',w.entry->'p') as result
      from jsonb_array_elements(case when jsonb_typeof(source.data->'hall')='array' then source.data->'hall' else '[]'::jsonb end) h
      cross join lateral jsonb_array_elements(case when jsonb_typeof(h->'w')='array' then h->'w' else '[]'::jsonb end)
        with ordinality w(entry,pos)
        where w.entry->>'id'=p_student or (not(w.entry ? 'id') and w.entry->>'name'=pupil->>'name')
    union all
    select jsonb_build_object('kind','duel','group_name',source.name,'id',d.id,'course',d.course,'at',d.done_at,
      'score',case when d.a=p_student then d.a_score else d.b_score end,
      'result',case when d.winner='draw' then 'draw' when d.winner=p_student then 'win' else 'loss' end)
      from public.duels d where d.group_id=source.id and d.done_at is not null and d.winner is not null and p_student in (d.a,d.b)
  ) own_results;
  select min((a.entry->>'place')::int) into season_best
    from jsonb_array_elements(achievements) a(entry) where a.entry->>'kind'='season';
  if (pupil->>'seasonBest') ~ '^(10|[1-9])$' then
    season_best := least(season_best,(pupil->>'seasonBest')::int);
  end if;
  if season_best is not null then pupil := jsonb_set(pupil,'{seasonBest}',to_jsonb(season_best)); end if;
  target_data := jsonb_set(target_data,'{students}',(case when jsonb_typeof(target_data->'students')='array'
    then target_data->'students' else '[]'::jsonb end)||jsonb_build_array(pupil));
  if length(target_data::text)>900000 then raise exception 'transfer_too_large'; end if;

  update public.student_homework_archive set group_id=target.id
    where group_id=source.id and student_id=p_student;
  insert into public.student_homework_archive(group_id,student_id,homework_id,entry)
    select target.id,p_student,h.id,jsonb_build_object(
      'id',h.id,'group_name',source.name,'title',h.title,'body',h.body,'note',a.note,
      'status',a.status,'teacher_note',a.teacher_note,'got',a.points,'at',a.updated_at,
      'files',coalesce((select jsonb_agg(jsonb_build_object('id',f.id,'name',f.name,'mime',f.mime,'size',f.size))
        from public.hw_files f where f.homework_id=h.id and f.group_id=source.id and f.student_id=p_student and f.ready),'[]'::jsonb)
    )
    from public.homework h join public.submissions a on a.homework_id=h.id and a.student_id=p_student
    where h.group_id=source.id
    on conflict (group_id,student_id,homework_id) do update set entry=excluded.entry ||
      jsonb_build_object('files',coalesce((select jsonb_agg(distinct af.item) from
        jsonb_array_elements((student_homework_archive.entry->'files')||(excluded.entry->'files')) af(item)),'[]'::jsonb));
  update public.hw_files set group_id=target.id,homework_id=null
    where group_id=source.id and student_id=p_student and ready and homework_id in (
      select homework_id from public.student_homework_archive where group_id=target.id and student_id=p_student
    );
  update public.hw_files f set group_id=target.id
    where f.group_id=source.id and f.student_id=p_student and f.homework_id is null and exists (
      select 1 from public.student_homework_archive a, lateral jsonb_array_elements(a.entry->'files') af
      where a.group_id=target.id and a.student_id=p_student and af->>'id'=f.id::text
    );

  delete from public.lesson_date_drops where group_id=source.id and student_id=p_student;
  update public.wallets set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.wallet_log set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.oasis_cities set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.lesson_progress set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.lesson_receipts set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.listens set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.prayer_log set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.student_activity set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.visit_log set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.student_avatars set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.student_keys set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.parent_keys set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.parent_limits set group_id=target.id where group_id=source.id and student_id=p_student;
  update public.parent_notes set group_id=target.id where group_id=source.id and student_id=p_student;
  -- End old sessions so they cannot be reused if the pupil returns to this group.
  update public.student_sessions set expires_at=now()
    where group_id=source.id and student_id=p_student and expires_at>now();
  update public.parent_sessions set expires_at=now()
    where group_id=source.id and student_id=p_student and expires_at>now();
  update public.groups set data=source_data,version=version+1,updated_at=now(),updated_by=teacher.id where id=source.id;
  update public.groups set data=target_data,version=version+1,updated_at=now(),updated_by=teacher.id where id=target.id;
  insert into public.student_group_moves(student_id,from_group,from_slug,to_group,achievements)
    values(p_student,source.id,source.slug,target.id,achievements);
  return jsonb_build_object('ok',true,'slug',target.slug);
end $$;

create or replace function public.student_move_history(
  p_slug text, p_student text, p_token text default null, p_stoken text default null, p_ptoken text default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  g public.groups := public._g(p_slug);
  viewer jsonb := public._viewer(g,p_token,p_stoken,p_ptoken);
  origins jsonb;
  work jsonb;
  results jsonb;
begin
  if viewer is null or (viewer->>'t' is null and coalesce(viewer->>'s',viewer->>'p') is distinct from p_student)
    then raise exception 'forbidden'; end if;
  if public._student_ok(g,p_student) is not true then raise exception 'not_found'; end if;
  with recursive past(id) as (
    select g.id union
    select m.from_group from public.student_group_moves m join past p on p.id=m.to_group where m.student_id=p_student
  )
  , moves as (
    select m.from_slug,m.achievements from public.student_group_moves m join past p on p.id=m.to_group
    where m.student_id=p_student and m.from_slug<>g.slug
  ) select coalesce((select jsonb_agg(distinct m.from_slug) from moves m),'[]'::jsonb),
    coalesce((select jsonb_agg(a.entry order by a.entry->>'at' desc) from (
      select distinct e.entry from moves m cross join lateral jsonb_array_elements(m.achievements) e(entry)
    ) a),'[]'::jsonb) into origins,results;
  select coalesce(jsonb_agg(a.entry order by a.entry->>'at' desc),'[]'::jsonb) into work
    from public.student_homework_archive a where a.group_id=g.id and a.student_id=p_student;
  return jsonb_build_object('origins',origins,'homework',work,'achievements',results);
end $$;

create or replace function public.student_move_file(
  p_slug text, p_id uuid, p_ptoken text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  g public.groups := public._g(p_slug);
  viewer jsonb := public._viewer(g,null,null,p_ptoken);
  f public.hw_files;
begin
  if viewer->>'p' is null then raise exception 'forbidden'; end if;
  select * into f from public.hw_files where id=p_id and group_id=g.id and student_id=viewer->>'p' and ready;
  if not found or not exists (
    select 1 from public.student_homework_archive a, lateral jsonb_array_elements(a.entry->'files') af(item)
      where a.group_id=g.id and a.student_id=f.student_id and af.item->>'id'=p_id::text
  ) then raise exception 'not_found'; end if;
  perform public._ticket(f.path,'r',15);
  return jsonb_build_object('path',f.path,'name',f.name,'mime',f.mime,'size',f.size);
end $$;

revoke all on function public.student_move_group(text,text,text,text),
  public.student_move_history(text,text,text,text,text), public.student_move_file(text,uuid,text) from public;
grant execute on function public.student_move_group(text,text,text,text),
  public.student_move_history(text,text,text,text,text), public.student_move_file(text,uuid,text) to anon,authenticated;
