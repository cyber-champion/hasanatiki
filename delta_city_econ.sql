-- Этап 2б: рост цен и улучшения до 4 уровней (город).
-- Цена n-го здания одного вида: база × 1,25^(сколько уже построено). Улучшение: база × 2, × 4, × 8 (до уровня 4).
-- Эффект уровня: работа/радость ×1,5 / ×2 / ×3; жители дома 4/6/9/13, башни 12/18/27/40; вода колодца 12/18/27/40.
-- Безопасно запускать повторно.
create or replace function _cl_lv(lv jsonb, k text) returns int language sql immutable as $$
  select case lv->>k when '2' then 2 when '3' then 3 when '4' then 4 else 1 end $$;
create or replace function _cl_mult(l int) returns numeric language sql immutable as $$
  select (array[1,1.5,2,3])[least(4,greatest(1,l))] $$;
create or replace function _cl_cap(p_code text, l int) returns int language sql immutable as $$
  select case p_code when 'house' then (array[4,6,9,13])[least(4,greatest(1,l))]
                     when 'tower' then (array[12,18,27,40])[least(4,greatest(1,l))] else 0 end $$;
create or replace function _cl_water(l int) returns int language sql immutable as $$
  select (array[12,18,27,40])[least(4,greatest(1,l))] $$;
create or replace function _city_pop(p jsonb, lv jsonb) returns int language sql immutable as $$
  select least(coalesce(sum(_cl_cap(t.v,_cl_lv(lv,t.k))),0),
               coalesce(sum(case when t.v='well' then _cl_water(_cl_lv(lv,t.k)) else 0 end),0))::int
    from jsonb_each_text(coalesce(p,'{}'::jsonb)) as t(k,v) $$;
create or replace function _city_cost(p_code text, p_cnt int) returns int language sql immutable as $$
  select ceil(c.cost * power(1.25, greatest(0,p_cnt)))::int from _oasis_city_catalog() c where c.code=p_code $$;
create or replace function _city_up_cost(p_code text, p_lv int) returns int language sql immutable as $$
  select (c.cost * (array[2,4,8])[least(3,greatest(1,p_lv))])::int from _oasis_city_catalog() c where c.code=p_code $$;
revoke all on function _cl_lv(jsonb,text), _cl_mult(int), _cl_cap(text,int), _cl_water(int), _city_pop(jsonb,jsonb), _city_cost(text,int), _city_up_cost(text,int) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.oasis_city(p_slug text, p_stoken text, p_action text DEFAULT 'view'::text, p_code text DEFAULT NULL::text, p_slot integer DEFAULT NULL::integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
declare s student_sessions := _wauth(p_slug, p_stoken); g groups;
        c oasis_cities; peer oasis_cities; w wallets; building record; n integer;
        market jsonb; catalog jsonb; map jsonb; residents integer; st record; inc_n integer; inc_rate numeric; inc_pend integer; cur_lv integer; cost_now integer; upcost jsonb;
begin
  if p_action is null or p_action not in ('view','build','pave','claim','upgrade','income','move','demolish','harvest','offer','cancel','trade','meal')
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

  if p_action in ('build','pave','claim','upgrade','income','harvest') then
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
      cost_now := _city_cost(p_code,(select count(*) from jsonb_each_text(c.plots) as t(k,v) where v=p_code)::integer);
      if w.dates < cost_now then raise exception 'poor'; end if;
      update wallets set dates=dates-cost_now, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_build',-cost_now,0,p_code);
      c.plots := c.plots || jsonb_build_object(p_slot::text,p_code);
      if c.specialty is null and p_code in ('bakery','garden') then
        c.specialty := case p_code when 'bakery' then 'bread' else 'fruit' end;
        c.lesson_cursor := greatest(0,w.lessons-1);
      end if;
    when 'pave' then
      if c.paved then raise exception 'city_paved'; end if;
      if w.dates < 20 then raise exception 'poor'; end if;
      update wallets set dates=dates-20, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_build',-20,0,'asphalt');
      c.paved := true;
    when 'claim' then
      if p_code is null or p_code not in ('first','paved','mosque','water','work','joy','green','knowledge','pop20') then raise exception 'bad_input'; end if;
      if p_code = any(c.goals) then raise exception 'city_claimed'; end if;
      select coalesce(sum(_cl_cap(v,_cl_lv(c.levels,k))),0)::integer as cap,
             coalesce(sum(case when v='well' then _cl_water(_cl_lv(c.levels,k)) else 0 end),0)::integer as wat,
             coalesce(sum(ceil((case v when 'bakery' then 6 when 'garden' then 6 when 'market' then 8 when 'workshop' then 10 when 'school' then 6 when 'clinic' then 6 when 'mosque' then 3 when 'library' then 3 when 'madrasa' then 5 when 'university' then 8 when 'bathhouse' then 3 else 0 end)*_cl_mult(_cl_lv(c.levels,k)))),0)::integer as jobs,
             coalesce(sum(ceil((case v when 'park' then 3 when 'flowers' then 1 when 'palms' then 2 when 'fountain' then 3 when 'bathhouse' then 3 when 'mosque' then 2 when 'library' then 2 when 'madrasa' then 1 else 0 end)*_cl_mult(_cl_lv(c.levels,k)))),0)::integer as joy,
             count(*) filter (where v='mosque') as mq, count(*) filter (where v='park') as pk,
             count(*) filter (where v='flowers') as fl, count(*) filter (where v='palms') as pl,
             count(*) filter (where v='school') as sc, count(*) filter (where v='library') as lb,
             count(*) filter (where v='madrasa') as md
        into st from jsonb_each_text(c.plots) as plot(k,v);
      n := least(st.cap,st.wat);
      if not (case p_code
        when 'first' then n>=4 when 'paved' then c.paved when 'mosque' then st.mq>0
        when 'water' then st.cap>0 and st.wat>=st.cap
        when 'work' then n>0 and st.jobs>=ceil(n/2.0)
        when 'joy' then n>0 and st.joy>=ceil(n/3.0)
        when 'green' then st.pk>0 and st.fl>0 and st.pl>0
        when 'knowledge' then st.sc>0 and st.lb>0 and st.md>0
        else n>=20 end) then raise exception 'city_goal'; end if;
      update wallets set dates=dates+5, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_goal',5,0,p_code);
      c.goals := c.goals || array[p_code];
    when 'upgrade' then
      if p_slot is null or p_slot not between 0 and 35 or not (c.plots ? p_slot::text) then raise exception 'bad_input'; end if;
      cur_lv := _cl_lv(c.levels,p_slot::text);
      if cur_lv >= 4 then raise exception 'city_maxed'; end if;
      select * into building from _oasis_city_catalog() where code=c.plots->>(p_slot::text);
      cost_now := _city_up_cost(building.code,cur_lv);
      if w.dates < cost_now then raise exception 'poor'; end if;
      update wallets set dates=dates-cost_now, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_build',-cost_now,0,'upgrade:'||building.code||':'||(cur_lv+1));
      c.levels := c.levels || jsonb_build_object(p_slot::text,(cur_lv+1)::text);
    when 'income' then
      select count(*) into inc_n from jsonb_object_keys(c.plots);
      inc_rate := _oasis_city_rate(g.data, inc_n);
      inc_pend := floor(inc_rate*least(extract(epoch from now()-c.income_at)::numeric/86400.0,2))::integer;
      if inc_pend < 1 then raise exception 'city_income_wait'; end if;
      update wallets set dates=dates+inc_pend, updated_at=now()
       where group_id=g.id and student_id=s.student_id returning * into w;
      insert into wallet_log(group_id,student_id,kind,dates,pearls,note)
      values (g.id,s.student_id,'city_income',inc_pend,0,'city');
      c.income_at := case when now()-c.income_at >= interval '2 days' then now()
                          else c.income_at + interval '1 day' * (inc_pend/inc_rate)::double precision end;
    when 'move' then
      -- перенос здания бесплатный: p_slot — откуда, p_code — номер свободного участка, куда
      if p_slot is null or p_slot not between 0 and 35 or p_code is null or p_code !~ '^[0-9]{1,2}$'
         or p_code::integer not between 0 and 35 or p_code::integer = p_slot then raise exception 'bad_input'; end if;
      if not (c.plots ? p_slot::text) then raise exception 'bad_input'; end if;
      if c.plots ? (p_code::integer)::text then raise exception 'city_occupied'; end if;
      c.levels := case when c.levels ? p_slot::text then (c.levels - p_slot::text) || jsonb_build_object((p_code::integer)::text, c.levels->>(p_slot::text)) else c.levels end;
      c.plots := (c.plots - p_slot::text) || jsonb_build_object((p_code::integer)::text, c.plots->>(p_slot::text));
    when 'demolish' then
      -- снос: финики не возвращаются; запасы товара и обмен остаются как были
      if p_slot is null or p_slot not between 0 and 35 or not (c.plots ? p_slot::text) then raise exception 'bad_input'; end if;
      c.levels := c.levels - p_slot::text;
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
    update oasis_cities set plots=c.plots,goals=c.goals,levels=c.levels,income_at=c.income_at,paved=c.paved,specialty=c.specialty,bread=c.bread,fruit=c.fruit,
                            lesson_cursor=c.lesson_cursor,offering=c.offering,meals=c.meals
     where group_id=g.id and student_id=s.student_id;
  end if;

  map := coalesce(c.plots,'{}'::jsonb);
  residents := _city_pop(map,c.levels);
  select coalesce(jsonb_agg(jsonb_build_object('student',o.student_id,'good',o.specialty)
                            order by o.student_id),'[]'::jsonb) into market
    from oasis_cities o
   where o.group_id=g.id and o.offering and o.student_id<>s.student_id
     and _oasis_city_enabled(g,o.student_id)
     and not coalesce(g.data->'students','[]'::jsonb) @> jsonb_build_array(jsonb_build_object('id',o.student_id,'hid',true));
  select jsonb_object_agg(code,jsonb_build_object('cost',_city_cost(code,(select count(*) from jsonb_each_text(map) as t(k,v) where v=code)::integer),'lessons',lessons,'base',cost)) into catalog from _oasis_city_catalog();
  select coalesce(jsonb_object_agg(k,_city_up_cost(v,_cl_lv(c.levels,k))) filter (where _cl_lv(c.levels,k)<4),'{}'::jsonb) into upcost from jsonb_each_text(map) as t(k,v);

  return jsonb_build_object('plots',map,'population',residents,'catalog',catalog,
    'balance',coalesce(w.dates,0),'lessons',coalesce(w.lessons,0),'specialty',c.specialty,
    'bread',coalesce(c.bread,0),'fruit',coalesce(c.fruit,0),'offering',coalesce(c.offering,false),
    'ready',case when c.specialty is not null then greatest(0,least(10,coalesce(w.lessons,0)-c.lesson_cursor))*2 else 0 end,
    'meals',coalesce(c.meals,0),'paved',coalesce(c.paved,false),'levels',coalesce(c.levels,'{}'::jsonb),'upcost',upcost,'goals',to_jsonb(coalesce(c.goals,'{}'::text[])),
    'income',coalesce(floor(_oasis_city_rate(g.data,(select count(*) from jsonb_object_keys(coalesce(c.plots,'{}'::jsonb))))*least(extract(epoch from now()-c.income_at)::numeric/86400.0,2))::integer,0),
    'income_rate',round(_oasis_city_rate(g.data,(select count(*) from jsonb_object_keys(coalesce(c.plots,'{}'::jsonb)))),1),'market',market);
end $function$;

CREATE OR REPLACE FUNCTION public.oasis_city_peek(p_slug text, p_token text, p_stoken text, p_ptoken text, p_student text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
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
  residents := _city_pop(map, c.levels);
  return jsonb_build_object('off', false, 'plots', map, 'population', coalesce(residents, 0), 'specialty', c.specialty, 'paved', coalesce(c.paved, false), 'levels', coalesce(c.levels, '{}'::jsonb));
end $function$;
