CREATE OR REPLACE FUNCTION public._msg_json(m messages)
 RETURNS json
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  select json_build_object('to', (select coalesce(_homework_teacher_label(tt.name), tt.name) from teachers tt where tt.id = m.to_teacher), 'id', m.id, 'by_teacher', m.by_teacher, 'body', m.body, 'dur', m.dur, 'sura', m.sura, 'created_at', m.created_at,
    'ann', m.ann, 'edited', m.edited_at,
    'teacher_id', m.teacher_id, 'teacher', (select t.name from teachers t where t.id = m.teacher_id),
    'file', (select json_build_object('id', f.id, 'name', f.name, 'mime', f.mime, 'size', f.size) from hw_files f where f.id = m.file_id and f.ready))
$function$
;
