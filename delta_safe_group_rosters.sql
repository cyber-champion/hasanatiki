-- Apply a reviewed change list to the latest saved roster. Other teachers'
-- unrelated edits, pupil profiles, and existing homework recipients stay intact.
create or replace function public.teacher_apply_subgroup_changes(
  p_token text, p_slug text, p_changes jsonb
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  teacher public.teachers := public._who(p_token);
  selected public.groups := public._g(p_slug);
  cohorts jsonb;
  revised jsonb := '[]'::jsonb;
  cohort jsonb;
  change jsonb;
  members jsonb;
  student_id text;
begin
  if not public._can(teacher,selected.id) then raise exception 'forbidden'; end if;
  if jsonb_typeof(p_changes) is distinct from 'array' then raise exception 'bad_input'; end if;
  if exists(select 1 from jsonb_array_elements(p_changes) e where
    jsonb_typeof(e->'subgroup') is distinct from 'string'
    or jsonb_typeof(e->'student') is distinct from 'string'
    or jsonb_typeof(e->'member') is distinct from 'boolean'
  ) then raise exception 'bad_input'; end if;
  if jsonb_array_length(p_changes)<>(select count(distinct (e->>'subgroup',e->>'student')) from jsonb_array_elements(p_changes) e) then
    raise exception 'bad_input';
  end if;

  select * into strict selected from public.groups g where g.id=selected.id for update;
  if not public._can(teacher,selected.id) then raise exception 'forbidden'; end if;
  cohorts:=coalesce(selected.data->'subgroups','[]');
  if exists(select 1 from jsonb_array_elements(p_changes) e where not exists(
    select 1 from jsonb_array_elements(cohorts) c where c->>'id'=e->>'subgroup'
  )) then raise exception 'subgroup_missing'; end if;
  if exists(select 1 from jsonb_array_elements(p_changes) e
    where public._student_ok(selected,e->>'student') is not true
  ) then raise exception 'roster_student_unavailable'; end if;

  for cohort in select value from jsonb_array_elements(cohorts) loop
    members:=coalesce(cohort->'students','[]');
    for change in select value from jsonb_array_elements(p_changes) where value->>'subgroup'=cohort->>'id' loop
      student_id:=change->>'student';
      if change->'member'='true' and not (members ? student_id) then
        members:=members||to_jsonb(student_id);
      elsif change->'member'='false' then
        members:=members-student_id;
      end if;
    end loop;
    revised:=revised||jsonb_build_array(jsonb_set(cohort,'{students}',members));
  end loop;
  if revised is distinct from cohorts then
    update public.groups set data=jsonb_set(data,'{subgroups}',revised),
      version=version+1,updated_at=now(),updated_by=teacher.id where id=selected.id;
  end if;
  return jsonb_build_object('ok',true);
end $$;

revoke all on function public.teacher_apply_subgroup_changes(text,text,jsonb) from public, anon, authenticated;
grant execute on function public.teacher_apply_subgroup_changes(text,text,jsonb) to anon, authenticated;
