-- Teachers may moderate pupil messages in their own group. Parent and other teacher messages keep their original ownership rules.
CREATE OR REPLACE FUNCTION public.msg_delete(p_slug text, p_id uuid, p_token text DEFAULT NULL::text, p_stoken text DEFAULT NULL::text, p_ptoken text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare g groups; v jsonb; m messages;
begin
  g := _g(p_slug); v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then raise exception 'auth'; end if;
  select * into m from messages where id = p_id and group_id = g.id for update;
  if not found then raise exception 'not_found'; end if;
  if v ? 't' then
    if (m.by_teacher and m.teacher_id is distinct from (v->>'t')::uuid)
       or (not m.by_teacher and (m.student_id like 'p:%' or _student_ok(g,m.student_id) is not true)) then
      raise exception 'forbidden';
    end if;
  elsif v ? 's' then
    if m.by_teacher or m.student_id is distinct from (v->>'s') then raise exception 'forbidden'; end if;
  else
    if m.by_teacher or m.student_id is distinct from 'p:' || (v->>'p') then raise exception 'forbidden'; end if;
  end if;
  delete from messages where id = m.id;
  if m.file_id is not null and not m.ann
     and not exists(select 1 from messages where file_id=m.file_id)
     and not exists(select 1 from ann_sched where file_id=m.file_id and not canceled and sent_at is null) then
    delete from hw_files where id=m.file_id and group_id=g.id and homework_id is null;
  end if;
  return json_build_object('ok', true);
end $function$
;
