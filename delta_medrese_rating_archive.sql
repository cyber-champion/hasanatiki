create or replace function public.group_get(
  p_slug text, p_token text default null, p_stoken text default null, p_ptoken text default null
) returns json
language plpgsql stable security definer set search_path = public, extensions as $$
declare g groups; v jsonb; roster json; successor json;
begin
  select * into g from groups where slug = lower(trim(p_slug));
  if not found then raise exception 'not_found'; end if;
  v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then
    select coalesce(json_agg(json_build_object('id', e->>'id', 'name', e->>'name') order by e->>'name'), '[]'::json)
      into roster
      from jsonb_array_elements(case when jsonb_typeof(g.data->'students') = 'array' then g.data->'students' else '[]'::jsonb end) e
     where coalesce(e->>'hid', 'false') <> 'true';
    if json_array_length(roster) = 0 and g.data ? 'successorSlug' then
      select json_build_object('slug', dest.slug, 'name', dest.name) into successor
        from groups dest
       where dest.slug = g.data->>'successorSlug' and dest.id <> g.id;
    end if;
    return json_build_object('slug', g.slug, 'name', g.name, 'closed', true, 'students', roster, 'successor', successor);
  end if;
  return json_build_object('slug', g.slug, 'name', g.name, 'version', g.version,
    'data', case when v ? 't' then g.data else _subgroup_data_for(g.data, coalesce(v->>'s', v->>'p')) end,
    'updated_at', g.updated_at, 'viewer', v, 'shared_profiles',
    case when v ? 't' then hasanatiki_private.shared_group_summary(g.id, (v->>'t')::uuid) end);
end $$;

-- Preserve the recent journal used by the current and previous weekly tables.
update public.groups
   set data = jsonb_set(data, '{logKeep}', '2400'::jsonb), version = version + 1, updated_at = now()
 where slug = '7hbdxa'
   and coalesce(case when data->>'logKeep' ~ '^[0-9]+$' then (data->>'logKeep')::numeric end, 0) < 2400;

-- Give old invitations a destination without granting access to the archive.
update public.groups archived
   set data = jsonb_set(archived.data, '{successorSlug}', to_jsonb(destination.slug)),
       version = archived.version + 1, updated_at = now()
  from public.groups destination
 where archived.slug = 'wxqnvd' and destination.slug = '7hbdxa'
   and archived.data->>'successorSlug' is distinct from destination.slug
   and not exists (
     select 1 from jsonb_array_elements(archived.data->'students') pupil
     where coalesce(pupil->>'hid', 'false') <> 'true'
   );
