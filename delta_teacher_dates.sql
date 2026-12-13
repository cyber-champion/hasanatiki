create table if not exists hasanatiki_private.teacher_date_grants (
  group_id uuid not null references public.groups(id) on delete cascade,
  teacher_id uuid not null references public.teachers(id) on delete cascade,
  request_id uuid not null,
  recipients text[] not null,
  amount integer not null,
  note text not null,
  primary key (group_id,teacher_id,request_id)
);
revoke all on hasanatiki_private.teacher_date_grants from public, anon, authenticated;

create or replace function public.teacher_grant_dates(
  p_token text, p_slug text, p_request uuid, p_students text[], p_amount integer, p_note text
) returns json
language plpgsql security definer set search_path = '' as $function$
declare
  teacher public.teachers := public._who(p_token);
  classroom public.groups := public._g(p_slug);
  receipt hasanatiki_private.teacher_date_grants;
  recipients text[];
  reason text := btrim(coalesce(p_note,''));
  sid text;
begin
  if public._can(teacher,classroom.id) is not true then raise exception 'forbidden'; end if;
  if p_request is null or p_amount is null or p_amount not between 1 and 1000
     or coalesce(cardinality(p_students),0) not between 1 and 200 or length(reason)>60
     or exists (select 1 from unnest(p_students) as ids(id) where id is null or length(id) not between 1 and 80) then
    raise exception 'bad_input';
  end if;
  select array_agg(distinct id order by id) into recipients from unnest(p_students) as ids(id);
  perform pg_advisory_xact_lock(hashtextextended('teacher-dates:'||p_request,0));
  select * into receipt from hasanatiki_private.teacher_date_grants
   where group_id=classroom.id and teacher_id=teacher.id and request_id=p_request;
  if found then
    if (receipt.recipients,receipt.amount,receipt.note) is distinct from (recipients,p_amount,reason) then
      raise exception 'bad_input';
    end if;
    return json_build_object('recipients',cardinality(recipients),'amount',p_amount);
  end if;

  foreach sid in array recipients loop
    perform hasanatiki_private.lock_shared_student(classroom.id,sid);
  end loop;
  select * into strict classroom from public.groups where id=classroom.id for key share;
  if public._can(teacher,classroom.id) is not true then raise exception 'forbidden'; end if;
  if exists (
    select 1 from unnest(recipients) as ids(id)
    where not exists (
      select 1 from jsonb_array_elements(coalesce(classroom.data->'students','[]'::jsonb)) s
       where s->>'id'=ids.id and coalesce(s->>'hid','false')<>'true'
    )
  ) then raise exception 'dates_roster_changed'; end if;

  insert into hasanatiki_private.teacher_date_grants(group_id,teacher_id,request_id,recipients,amount,note)
  values (classroom.id,teacher.id,p_request,recipients,p_amount,reason);

  foreach sid in array recipients loop
    perform public._wallet(classroom.id,sid);
    update public.wallets set dates=dates+p_amount, earned=earned+p_amount, updated_at=now()
     where group_id=classroom.id and student_id=sid;
    insert into public.wallet_log(group_id,student_id,kind,dates,pearls,note)
    values (classroom.id,sid,'teacher_dates',p_amount,0,teacher.name||case when reason='' then '' else ' · '||reason end);
  end loop;
  return json_build_object('recipients',cardinality(recipients),'amount',p_amount);
end $function$;

revoke all on function public.teacher_grant_dates(text,text,uuid,text[],integer,text) from public, anon, authenticated;
grant execute on function public.teacher_grant_dates(text,text,uuid,text[],integer,text) to anon, authenticated;
