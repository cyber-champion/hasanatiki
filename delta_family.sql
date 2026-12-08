-- Семьи: учитель объединяет братьев и сестёр (поле fam у учеников в данных группы).
-- Родитель входит по коду одного ребёнка — остальные дети семьи появляются в его кабинете сами.
alter table parent_sessions add column if not exists via text;

create or replace function parent_siblings(p_ptoken text, p_have text[] default '{}') returns json
language plpgsql security definer set search_path = public, extensions as $$
declare p parent_sessions; g groups; fam text; peers text[]; items json[] := '{}'; dropped json; e record; tok text;
begin
  p := _pauth(p_ptoken);
  select * into g from groups where id = p.group_id;
  select coalesce(x->>'fam', '') into fam
    from jsonb_array_elements(case when jsonb_typeof(g.data->'students') = 'array' then g.data->'students' else '[]'::jsonb end) x
   where x->>'id' = p.student_id limit 1;
  fam := coalesce(fam, '');
  select coalesce(array_agg(x->>'id'), '{}') into peers
    from jsonb_array_elements(case when jsonb_typeof(g.data->'students') = 'array' then g.data->'students' else '[]'::jsonb end) x
   where fam <> '' and x->>'fam' = fam and x->>'id' <> p.student_id and coalesce(x->>'hid', 'false') <> 'true';
  -- сессии, выданные через этого ребёнка, но семью уже разъединили
  with d as (delete from parent_sessions where group_id = g.id and via = p.student_id and not (student_id = any(peers)) returning student_id)
  select coalesce(json_agg(student_id), '[]'::json) into dropped from d;
  delete from parent_sessions where expires_at < now();
  for e in
    select x->>'id' as id, x->>'name' as name
      from jsonb_array_elements(case when jsonb_typeof(g.data->'students') = 'array' then g.data->'students' else '[]'::jsonb end) x
     where (x->>'id') = any(peers) and not ((x->>'id') = any(coalesce(p_have, '{}')))
  loop
    tok := encode(extensions.gen_random_bytes(24), 'hex');
    insert into parent_sessions(token_hash, group_id, student_id, expires_at, via)
      values (_hash(tok), g.id, e.id, now() + interval '365 days', p.student_id);
    items := items || json_build_object('student_id', e.id, 'token', tok, 'name', e.name);
  end loop;
  return json_build_object('ok', true, 'group', g.name, 'siblings', to_json(items), 'drop', dropped);
end $$;

revoke all on function parent_siblings(text, text[]) from public;
grant execute on function parent_siblings(text, text[]) to anon, authenticated;
