-- Minimum time between accepted complete plays, measured from the audio/hm recordings
-- with no optional basmala. Repeat timing includes the shortest supported pause after every ayah.
alter table public.sura_secs
  add column if not exists player_secs integer,
  add column if not exists player_repeat_secs integer;

update public.sura_secs s
set player_secs = t.play, player_repeat_secs = t.repeat_play
from (values
  ('Аль-Фатиха',46,69),
  ('Аль-Мульк',642,963),
  ('Аль-Калам',651,977),
  ('Аль-Хакка',456,684),
  ('Аль-Мааридж',415,622),
  ('Нух',398,597),
  ('Аль-Джинн',490,735),
  ('Аль-Музаммиль',361,542),
  ('Аль-Муддассир',422,633),
  ('Аль-Кыяма',287,431),
  ('Аль-Инсан',499,748),
  ('Аль-Мурсалят',425,638),
  ('Ан-Наба',382,573),
  ('Ан-Назиат',380,571),
  ('Абаса',266,399),
  ('Ат-Таквир',201,302),
  ('Аль-Инфитар',166,249),
  ('Аль-Мутаффифин',385,578),
  ('Аль-Иншикак',216,324),
  ('Аль-Бурудж',222,333),
  ('Ат-Тарик',122,184),
  ('Аль-Аля',146,219),
  ('Аль-Гашия',204,306),
  ('Аль-Фаджр',305,458),
  ('Аль-Балад',167,251),
  ('Аш-Шамс',113,170),
  ('Аль-Лейль',151,226),
  ('Ад-Духа',80,120),
  ('Аш-Шарх',50,75),
  ('Ат-Тин',71,106),
  ('Аль-Алак',140,210),
  ('Аль-Кадр',54,81),
  ('Аль-Баййина',169,254),
  ('Аз-Зальзаля',74,112),
  ('Аль-Адият',80,120),
  ('Аль-Кариа',76,115),
  ('Ат-Такасур',61,92),
  ('Аль-Аср',28,43),
  ('Аль-Хумаза',65,98),
  ('Аль-Филь',45,67),
  ('Курайш',39,58),
  ('Аль-Маун',55,82),
  ('Аль-Кяусар',22,33),
  ('Аль-Кафирун',52,79),
  ('Ан-Наср',37,55),
  ('Аль-Масад',42,63),
  ('Аль-Ихлас',24,36),
  ('Аль-Фалак',35,53),
  ('Ан-Нас',44,67),
  ('Аят аль-Курси',58,88)
) t(sura,play,repeat_play)
where s.sura=t.sura and (s.player_secs,s.player_repeat_secs) is distinct from (t.play,t.repeat_play);

do $playback$
declare
  source text := pg_get_functiondef('public.listen_score(text,text,text,boolean)'::regprocedure);
  old_lookup constant text := 'select secs into seconds from sura_secs where sura = p_sura;';
  new_lookup constant text := $value$select secs,case when coalesce(p_rep,false) then player_repeat_secs else player_secs end
    into seconds,minimum_gap from sura_secs where sura = case when p_sura='Ад-Духаа' then 'Ад-Духа' else p_sura end;$value$;
  old_minimum constant text := 'minimum_gap := greatest(3, floor(seconds * case when coalesce(p_rep, false) then 1.5 else 0.9 end)::int);';
  new_minimum constant text := 'minimum_gap := coalesce(minimum_gap, greatest(3, floor(seconds * case when coalesce(p_rep, false) then 1.5 else 0.9 end)::int));';
begin
  if strpos(source,new_lookup)>0 and strpos(source,new_minimum)>0 then return; end if;
  if strpos(source,old_lookup)=0 or strpos(source,old_minimum)=0 then raise exception 'listen_score timing source changed'; end if;
  execute replace(replace(source,old_lookup,new_lookup),old_minimum,new_minimum);
end $playback$;

create table if not exists hasanatiki_private.listen_score_receipts (
  group_id uuid not null references public.groups(id) on delete cascade,
  student_id text not null,
  request_id uuid not null,
  sura text not null,
  repeated boolean not null,
  result json not null,
  primary key (group_id,student_id,request_id)
);
revoke all on hasanatiki_private.listen_score_receipts from public,anon,authenticated;

create or replace function public.listen_score_once(
  p_slug text,p_stoken text,p_sura text,p_rep boolean,p_request uuid
) returns json
language plpgsql security definer set search_path = '' as $function$
declare
  session_row public.student_sessions := public._wauth(p_slug,p_stoken);
  previous hasanatiki_private.listen_score_receipts;
  answer json;
begin
  if p_request is null or p_sura is null then raise exception 'bad_input'; end if;
  perform pg_advisory_xact_lock(hashtextextended('listen-score-once:'||p_request,0));
  select * into previous from hasanatiki_private.listen_score_receipts
   where group_id=session_row.group_id and student_id=session_row.student_id and request_id=p_request;
  if found then
    if previous.sura is distinct from p_sura or previous.repeated is distinct from coalesce(p_rep,false) then
      raise exception 'bad_input';
    end if;
    return previous.result;
  end if;

  answer := public.listen_score(p_slug,p_stoken,p_sura,p_rep);
  if answer->>'ok'='true' then
    insert into hasanatiki_private.listen_score_receipts(group_id,student_id,request_id,sura,repeated,result)
    values(session_row.group_id,session_row.student_id,p_request,p_sura,coalesce(p_rep,false),answer);
  end if;
  return answer;
end $function$;
revoke all on function public.listen_score_once(text,text,text,boolean,uuid) from public,anon,authenticated;
grant execute on function public.listen_score_once(text,text,text,boolean,uuid) to anon,authenticated;
