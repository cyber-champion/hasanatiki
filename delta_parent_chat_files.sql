create or replace function public.parent_chat_file_get(p_slug text,p_id uuid,p_ptoken text)
returns json language plpgsql security definer set search_path = '' as $function$
declare
  g public.groups := public._g(p_slug);
  viewer jsonb := public._viewer(g,null,null,p_ptoken);
  f public.hw_files;
begin
  if viewer->>'p' is null then raise exception 'auth'; end if;
  select * into f from public.hw_files x
  where x.id=p_id and x.group_id=g.id and x.ready and x.review_homework_id is null
    and exists(select 1 from public.messages m where m.group_id=g.id and m.file_id=x.id and m.student_id='p:'||(viewer->>'p'));
  if not found then raise exception 'not_found'; end if;
  perform public._ticket(f.path,'r',15);
  return json_build_object('path',f.path,'name',f.name,'mime',f.mime,'size',f.size);
end $function$;
revoke all on function public.parent_chat_file_get(text,uuid,text) from public,anon,authenticated;
grant execute on function public.parent_chat_file_get(text,uuid,text) to anon,authenticated;
