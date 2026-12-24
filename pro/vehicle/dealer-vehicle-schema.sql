-- Install after dealer-schema.sql, on the isolated dealership database only.
begin;
create table public.pt_vehicle_checks (
 vehicle_id uuid primary key references public.pt_vehicles(id) on delete restrict,
 checked_at timestamptz not null default now(),checked_by uuid references public.pt_staff(id),
 result jsonb not null check(jsonb_typeof(result)='object' and result->>'source'='DVSA MOT History')
);
alter table public.pt_vehicle_checks enable row level security;
revoke all on public.pt_vehicle_checks from public,anon,authenticated;
grant select on public.pt_vehicle_checks to authenticated;
grant select,insert,update on public.pt_vehicle_checks to service_role;
create policy vehicle_checks_read on public.pt_vehicle_checks for select to authenticated using ((select pt_private.is_member()));
create table pt_private.vehicle_check_attempts(id bigint generated always as identity primary key,vehicle_id uuid not null references public.pt_vehicles(id),actor_id uuid not null references public.pt_staff(id),attempted_at timestamptz not null default now());
create index on pt_private.vehicle_check_attempts(attempted_at);
create index on pt_private.vehicle_check_attempts(vehicle_id,attempted_at);
revoke all on pt_private.vehicle_check_attempts from public,anon,authenticated;
-- These public RPC entrypoints are not available to any browser/guest role. Their
-- definer functions check active admin membership even when invoked by Edge runtime.
create function public.pt_begin_vehicle_check(p_vehicle_id uuid,p_actor_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare v public.pt_vehicles%rowtype;
begin
 if not exists(select 1 from public.pt_staff where id=p_actor_id and role='admin' and active) then return jsonb_build_object('status',403,'error','Administrator only'); end if;
 select * into v from public.pt_vehicles where id=p_vehicle_id and stage<>'Sold';
 if not found then return jsonb_build_object('status',404,'error','Active stock only'); end if;
 perform pg_advisory_xact_lock(501926127);
 if exists(select 1 from pt_private.vehicle_check_attempts where vehicle_id=p_vehicle_id and attempted_at>now()-interval '2 minutes') or
 (select count(*) from pt_private.vehicle_check_attempts where attempted_at>now()-interval '1 hour')>=60 then
  return jsonb_build_object('status',429,'error','Lookup rate limit; please try later');
 end if;
 insert into pt_private.vehicle_check_attempts(vehicle_id,actor_id) values(p_vehicle_id,p_actor_id);
 return jsonb_build_object('status',200,'registration',v.registration,'make',v.make,'model',v.model);
end $$;
create function public.pt_save_vehicle_check(p_vehicle_id uuid,p_actor_id uuid,p_expected_registration text,p_expected_make text,p_expected_model text,p_result jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare v public.pt_vehicles%rowtype; expiry date;
begin
 if not exists(select 1 from public.pt_staff where id=p_actor_id and role='admin' and active) then raise exception 'Administrator only'; end if;
 select * into v from public.pt_vehicles where id=p_vehicle_id and stage<>'Sold' for update;
 if not found or (v.registration,v.make,v.model) is distinct from (p_expected_registration,p_expected_make,p_expected_model) then raise exception 'Vehicle changed'; end if;
 if p_result->>'source' is distinct from 'DVSA MOT History' or upper(regexp_replace(v.registration,'[^A-Za-z0-9]','','g')) is distinct from p_result->>'registration' then raise exception 'Identity mismatch'; end if;
 if p_result->>'mot_expiry' is not null then expiry:=(p_result->>'mot_expiry')::date; end if;
 insert into public.pt_vehicle_checks(vehicle_id,checked_at,checked_by,result) values(p_vehicle_id,now(),p_actor_id,p_result)
 on conflict(vehicle_id) do update set checked_at=excluded.checked_at,checked_by=excluded.checked_by,result=excluded.result;
 -- A confirmed provider expiry updates MOT only. Never overwrite staff-entered mileage,
 -- recall judgement, service date, purchase price, photos or jobs. A missing expiry
 -- remains visible in the lookup result, and does not erase an existing date.
 if expiry is not null then update public.pt_vehicles set mot_due=expiry where id=p_vehicle_id; end if;
 insert into public.pt_audit(actor_id,actor_name,entity,action,record_id)
 values(p_actor_id,(select name from public.pt_staff where id=p_actor_id),'pt_vehicle_checks','DVSA verified',p_vehicle_id::text);
 return jsonb_build_object('status',200);
end $$;
revoke all on function public.pt_begin_vehicle_check(uuid,uuid),public.pt_save_vehicle_check(uuid,uuid,text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.pt_begin_vehicle_check(uuid,uuid),public.pt_save_vehicle_check(uuid,uuid,text,text,text,jsonb) to service_role;
commit;
