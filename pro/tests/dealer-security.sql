-- Execute only on a staging dealer project with dealer + vehicle schemas installed.
-- Requires two Auth test users (one active admin, one active staff), no real vehicles.
-- Replace UUID placeholders with valid TEST user IDs before execution. Entire test rolls back.
begin;
do $$ begin
 if exists(select 1 from public.vehicles) then raise exception 'Unexpected legacy schema'; end if;
exception when undefined_table then null; end $$;
insert into public.pt_staff(id,name,role,active)
values ('00000000-0000-4000-8000-000000000011','Test admin','admin',true),
       ('00000000-0000-4000-8000-000000000012','Test staff','staff',true)
on conflict(id) do nothing;
do $$ begin
 if has_table_privilege('anon','public.pt_vehicles','SELECT') then raise exception 'Anonymous vehicle read possible'; end if;
 if has_function_privilege('authenticated','public.pt_begin_vehicle_check(uuid,uuid)','EXECUTE') then raise exception 'Browser can invoke privileged claim'; end if;
 if has_function_privilege('authenticated','public.pt_save_vehicle_check(uuid,uuid,text,text,text,jsonb)','EXECUTE') then raise exception 'Browser can forge verified DVSA result'; end if;
 if has_table_privilege('authenticated','public.pt_vehicle_checks','INSERT') then raise exception 'Browser can insert official check'; end if;
 if has_table_privilege('authenticated','public.pt_audit','UPDATE') then raise exception 'Audit editable'; end if;
 if exists(select 1 from storage.buckets where id='pt-vehicle-photos' and public) then raise exception 'Photo bucket public'; end if;
end $$;
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000012',true);
do $$ declare n integer; v uuid; begin
 update public.pt_staff set role='admin' where id='00000000-0000-4000-8000-000000000012'; get diagnostics n=row_count;
 if n<>0 then raise exception 'Staff promoted themselves'; end if;
 insert into public.pt_vehicles(registration,make,model) values('TEST01','Ford','Puma') returning id into v;
 if not exists(select 1 from public.pt_jobs where vehicle_id=v and status='Pending') then raise exception 'Default tasks missing'; end if;
 begin
  update public.pt_vehicles set stage='Ready for sale' where id=v;
  raise exception 'UNEXPECTED_READY';
 exception when others then
  if sqlerrm='UNEXPECTED_READY' then raise; end if;
 end;
 begin perform public.pt_begin_vehicle_check(v,'00000000-0000-4000-8000-000000000012'); raise exception 'UNEXPECTED_RPC';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000013',true);
set local role authenticated;
do $$ begin if exists(select 1 from public.pt_vehicles) then raise exception 'Nonmember sees vehicles'; end if; end $$;
reset role;
rollback;
