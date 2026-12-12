-- Give each viewer the adjustment needed to calculate the same season standings.
-- The original group data and the existing membership filter stay in place.
create or replace function public._subgroup_data_for(p_data jsonb, p_student text) returns jsonb
language sql stable set search_path = '' as $$
  select case when jsonb_typeof(p_data->'subgroups') = 'array' then (
    with cohorts as (
      select cohort.value, cohort.ordinality,
             coalesce((cohort.value->'students') ? p_student, false) as visible
      from jsonb_array_elements(p_data->'subgroups') with ordinality cohort
    ), visible_students as (
      select distinct member.id
      from cohorts c
      cross join lateral jsonb_array_elements_text(
        case when jsonb_typeof(c.value->'students') = 'array'
             then c.value->'students' else '[]'::jsonb end
      ) member(id)
      where c.visible
    ), hidden_scores as (
      select student.id, sum((score.value #>> '{}')::numeric) as points
      from cohorts c
      cross join lateral jsonb_each(
        case when jsonb_typeof(c.value->'scores') = 'object'
             then c.value->'scores' else '{}'::jsonb end
      ) score
      join visible_students student on student.id = score.key
      where not c.visible and (score.value #>> '{}') ~ '^-?[0-9]+([.][0-9]+)?$'
      group by student.id
    )
    select p_data || jsonb_build_object(
      'subgroupMode', jsonb_array_length(p_data->'subgroups') > 0,
      'subgroups', coalesce((select jsonb_agg(value order by ordinality) from cohorts where visible), '[]'::jsonb),
      'rankHiddenScores', coalesce((select jsonb_object_agg(id, points) from hidden_scores where points <> 0), '{}'::jsonb)
    )
  ) else p_data end
$$;

revoke all on function public._subgroup_data_for(jsonb, text) from public, anon, authenticated;
