-- One pending surprise per pupil. Both RPCs serialize on that pupil's wallet.
create table if not exists public.lesson_date_drops (
  group_id uuid not null,
  student_id text not null,
  ticket uuid not null,
  offered_at timestamptz not null,
  claimed_at timestamptz,
  primary key (group_id, student_id),
  foreign key (group_id, student_id) references public.wallets(group_id, student_id) on delete cascade
);
alter table public.lesson_date_drops enable row level security;
revoke all on public.lesson_date_drops from public, anon, authenticated;

create or replace function public.lesson_date_offer(p_slug text, p_stoken text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  s public.student_sessions;
  offer_id uuid;
begin
  s := public._wauth(p_slug,p_stoken);
  perform public._wallet(s.group_id,s.student_id);
  insert into public.lesson_date_drops as d(group_id,student_id,ticket,offered_at)
  values(s.group_id,s.student_id,gen_random_uuid(),clock_timestamp())
  on conflict (group_id,student_id) do update
    set ticket=excluded.ticket, offered_at=excluded.offered_at, claimed_at=null
    where d.offered_at <= clock_timestamp()-interval '4 minutes'
  returning ticket into offer_id;
  return offer_id;
end $$;

create or replace function public.lesson_date_claim(p_slug text, p_stoken text, p_ticket uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare
  s public.student_sessions;
  d public.lesson_date_drops;
begin
  s := public._wauth(p_slug,p_stoken);
  perform public._wallet(s.group_id,s.student_id);
  select * into d from public.lesson_date_drops
    where group_id=s.group_id and student_id=s.student_id and ticket=p_ticket for update;
  if not found then return false; end if;
  if d.claimed_at is not null then return true; end if;
  -- The client shows ten seconds. Allow a short grace period for delivery.
  if clock_timestamp() > d.offered_at + interval '15 seconds' then return false; end if;
  update public.lesson_date_drops set claimed_at=clock_timestamp()
    where group_id=s.group_id and student_id=s.student_id;
  update public.wallets set dates=dates+1, earned=earned+1, updated_at=clock_timestamp()
    where group_id=s.group_id and student_id=s.student_id;
  insert into public.wallet_log(group_id,student_id,kind,dates,pearls,note)
    values(s.group_id,s.student_id,'lesson_bonus',1,0,'Пойманный финик');
  return true;
end $$;
revoke all on function public.lesson_date_offer(text,text), public.lesson_date_claim(text,text,uuid) from public;
grant execute on function public.lesson_date_offer(text,text), public.lesson_date_claim(text,text,uuid) to anon, authenticated;
