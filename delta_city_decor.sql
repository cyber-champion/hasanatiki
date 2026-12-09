-- «Мой город»: асфальт на дороги (20 фиников, один раз) и декор: клумба, фонтан, пальмовая роща. Безопасно запускать повторно.
alter table public.oasis_cities add column if not exists paved boolean not null default false;

create or replace function public._oasis_city_catalog()
returns table (code text, cost integer, lessons integer)
language sql immutable set search_path = pg_catalog as $$
  values ('well',6,0), ('house',5,0), ('garden',7,0), ('bakery',8,0),
         ('park',8,0), ('flowers',4,0), ('palms',6,0), ('fountain',10,0),
         ('mosque',15,1), ('school',16,2), ('tower',18,3),
         ('clinic',19,4), ('university',24,6)
$$;

create or replace function public.oasis_city(p_slug text, p_stoken text, p_action text default 'view',
  p_code text default null, p_slot integer default null) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare s student_sessions := _wauth(p_slug, p_stoken); g groups;
        c oasis_cities; peer oasis_cities; w wallets; building record; n integer;
        market jsonb; catalog jsonb; map jsonb; residents integer;
begin
  if p_action is null or p_action not in ('view','build','pave','move','demolish','harvest','offer','cancel','trade','meal')
  then raise exception 'bad_input'; end if;

  if p_action = 'view' then
    select * into g from groups where id = s.group_id;
  else
    -- Один порядок блокировок для всех городских действий внутри группы.
    perform pg_advisory_xact_lock(hashtextextended(s.group_id::text, 493401));
    select * into g from groups where id = s.group_id for share;
  end if;
  if _student_ok(g,s.student_id) is not true
     or coalesce(g.data->'students','[]'::jsonb) @> jsonb_build_array(jsonb_build_object('id',s.student_id,'hid',true))
  then raise exception 'sauth'; end if;
  if not _oasis_city_enabled(g,s.student_id) then raise exception 'city_off'; end if;

  if p_action <> 'view' then
    insert into oasis_cities(group_id,student_id) values (g.id,s.student_id) on conflict do nothing;
  end if;
  select * into c from oasis_cities where group_id=g.id and student_id=s.student_id;

  if p_action in ('build','pave','harvest') then
    w := _wallet(g.id,s.student_id);
  else
    select * into w from wallets where group_id=g.id and student_id=s.student_id;
  end if;

  case p_action
    when 'build' then
      select * into building from _oasis_city_catalog() where code=p_code;
      if not found or p_slot is null or p_slot not between 0 and 35 then raise exception 'bad_input'; end if;
      if c.plots ? p_slot::text then raise exception 'city_occupied'; end if;
      if w.lessons < building.lessons then raise exception 'city_lessons'; end if;
      if w.dates < building.cost then raise exception 'poor'; end if;
      update wallets set dates=dates-building.cost, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_build',-building.cost,0,p_code);
      c.plots := c.plots || jsonb_build_object(p_slot::text,p_code);
      if c.specialty is null and p_code in ('bakery','garden') then
        c.specialty := case p_code when 'bakery' then 'bread' else 'fruit' end;
        c.lesson_cursor := greatest(0,w.lessons-1);
      end if;
    when 'pave' then
      -- асфальт на все дороги города: один раз, за финики
      if c.paved then raise exception 'city_paved'; end if;
      if w.dates < 20 then raise exception 'poor'; end if;
      update wallets set dates=dates-20, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_build',-20,0,'asphalt');
      c.paved := true;
    when 'move' then
      -- перенос здания бесплатный: p_slot — откуда, p_code — номер свободного участка, куда
      if p_slot is null or p_slot not between 0 and 35 or p_code is null or p_code !~ '^[0-9]{1,2}$'
         or p_code::integer not between 0 and 35 or p_code::integer = p_slot then raise exception 'bad_input'; end if;
      if not (c.plots ? p_slot::text) then raise exception 'bad_input'; end if;
      if c.plots ? (p_code::integer)::text then raise exception 'city_occupied'; end if;
      c.plots := (c.plots - p_slot::text) || jsonb_build_object((p_code::integer)::text, c.plots->>(p_slot::text));
    when 'demolish' then
      -- снос: финики не возвращаются; запасы товара и обмен остаются как были
      if p_slot is null or p_slot not between 0 and 35 or not (c.plots ? p_slot::text) then raise exception 'bad_input'; end if;
      c.plots := c.plots - p_slot::text;
    when 'harvest' then
      n := least(10,w.lessons-c.lesson_cursor);
      if c.specialty is null or n <= 0 then raise exception 'city_harvest'; end if;
      if c.specialty='bread' then c.bread := c.bread+n*2; else c.fruit := c.fruit+n*2; end if;
      c.lesson_cursor := c.lesson_cursor+n;
    when 'offer' then
      if c.offering or c.specialty is null then raise exception 'city_offer'; end if;
      if (c.specialty='bread' and c.bread<2) or (c.specialty='fruit' and c.fruit<2)
      then raise exception 'city_goods'; end if;
      if c.specialty='bread' then c.bread := c.bread-2; else c.fruit := c.fruit-2; end if;
      c.offering := true;
    when 'cancel' then
      if not c.offering then raise exception 'city_offer'; end if;
      if c.specialty='bread' then c.bread := c.bread+2; else c.fruit := c.fruit+2; end if;
      c.offering := false;
    when 'trade' then
      select * into peer from oasis_cities where group_id=g.id and student_id=p_code and offering;
      if not found or peer.student_id=s.student_id or not _oasis_city_enabled(g,peer.student_id)
         or coalesce(g.data->'students','[]'::jsonb) @> jsonb_build_array(jsonb_build_object('id',peer.student_id,'hid',true))
      then raise exception 'city_offer'; end if;
      if (peer.specialty='bread' and c.fruit<2) or (peer.specialty='fruit' and c.bread<2)
      then raise exception 'city_goods'; end if;
      if peer.specialty='bread' then
        c.bread := c.bread+2; c.fruit := c.fruit-2; peer.fruit := peer.fruit+2;
      else
        c.fruit := c.fruit+2; c.bread := c.bread-2; peer.bread := peer.bread+2;
      end if;
      update oasis_cities set bread=peer.bread,fruit=peer.fruit,offering=false
       where group_id=g.id and student_id=peer.student_id;
    when 'meal' then
      if c.bread<2 or c.fruit<2 then raise exception 'city_goods'; end if;
      c.bread := c.bread-2; c.fruit := c.fruit-2; c.meals := c.meals+1;
    else null;
  end case;

  if p_action <> 'view' then
    update oasis_cities set plots=c.plots,paved=c.paved,specialty=c.specialty,bread=c.bread,fruit=c.fruit,
                            lesson_cursor=c.lesson_cursor,offering=c.offering,meals=c.meals
     where group_id=g.id and student_id=s.student_id;
  end if;

  map := coalesce(c.plots,'{}'::jsonb);
  select least(
    coalesce(sum(case v when 'house' then 4 when 'tower' then 12 else 0 end),0),
    count(*) filter (where v='well')*12) into residents from jsonb_each_text(map) as plot(k,v);
  select coalesce(jsonb_agg(jsonb_build_object('student',o.student_id,'good',o.specialty)
                            order by o.student_id),'[]'::jsonb) into market
    from oasis_cities o
   where o.group_id=g.id and o.offering and o.student_id<>s.student_id
     and _oasis_city_enabled(g,o.student_id)
     and not coalesce(g.data->'students','[]'::jsonb) @> jsonb_build_array(jsonb_build_object('id',o.student_id,'hid',true));
  select jsonb_object_agg(code,jsonb_build_object('cost',cost,'lessons',lessons)) into catalog from _oasis_city_catalog();

  return jsonb_build_object('plots',map,'population',residents,'catalog',catalog,
    'balance',coalesce(w.dates,0),'lessons',coalesce(w.lessons,0),'specialty',c.specialty,
    'bread',coalesce(c.bread,0),'fruit',coalesce(c.fruit,0),'offering',coalesce(c.offering,false),
    'ready',case when c.specialty is not null then greatest(0,least(10,coalesce(w.lessons,0)-c.lesson_cursor))*2 else 0 end,
    'meals',coalesce(c.meals,0),'paved',coalesce(c.paved,false),'market',market);
end $$;

create or replace function public.oasis_city_peek(p_slug text, p_token text, p_stoken text, p_ptoken text, p_student text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
declare g groups; v jsonb; c oasis_cities; map jsonb; residents integer;
begin
  select * into g from groups where slug = lower(btrim(coalesce(p_slug, '')));
  if not found then raise exception 'not_found'; end if;
  v := _viewer(g, p_token, p_stoken, p_ptoken);
  if v is null then raise exception 'auth'; end if;
  if not _student_ok(g, p_student) or not _oasis_city_enabled(g, p_student) then
    return jsonb_build_object('off', true);
  end if;
  select * into c from oasis_cities where group_id = g.id and student_id = p_student;
  map := coalesce(c.plots, '{}'::jsonb);
  select least(
    coalesce(sum(case val when 'house' then 4 when 'tower' then 12 else 0 end), 0),
    count(*) filter (where val = 'well') * 12) into residents from jsonb_each_text(map) as plot(k, val);
  return jsonb_build_object('off', false, 'plots', map, 'population', coalesce(residents, 0), 'specialty', c.specialty, 'paved', coalesce(c.paved, false));
end $$;

revoke all on function public.oasis_city_peek(text, text, text, text, text) from public;
grant execute on function public.oasis_city_peek(text, text, text, text, text) to anon, authenticated;
revoke all on function public._oasis_city_catalog() from public, anon, authenticated;
revoke all on function public.oasis_city(text,text,text,text,integer) from public;
grant execute on function public.oasis_city(text,text,text,text,integer) to anon, authenticated;

notify pgrst, 'reload schema';
