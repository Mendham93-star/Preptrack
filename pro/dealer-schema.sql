-- Fresh, dedicated Supabase project ONLY. Do not execute on existing Seacroft.
begin;
create schema if not exists pt_private;
revoke all on schema pt_private from public;
grant usage on schema pt_private to authenticated;

create table public.pt_staff (
 id uuid primary key references auth.users(id) on delete cascade, name text not null,
 role text not null check(role in ('admin','staff')), active boolean not null default true
);
create function pt_private.is_member() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.pt_staff where id=(select auth.uid()) and active)
$$;
create function pt_private.is_admin() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.pt_staff where id=(select auth.uid()) and active and role='admin')
$$;
revoke all on function pt_private.is_member(),pt_private.is_admin() from public;
grant execute on function pt_private.is_member(),pt_private.is_admin() to authenticated;
alter table public.pt_staff enable row level security;
revoke all on public.pt_staff from anon,authenticated;
grant select,update(name,role,active) on public.pt_staff to authenticated;
create policy staff_read on public.pt_staff for select to authenticated using ((select pt_private.is_member()));
create policy staff_update on public.pt_staff for update to authenticated using ((select pt_private.is_admin())) with check ((select pt_private.is_admin()));
create table public.pt_settings (
 id integer primary key check(id=1), dealer_name text not null, plan text not null default 'Professional',
 locations text not null default '', default_tasks text not null default 'Mechanical inspection\nMOT check\nValet\nFinal inspection'
);
insert into public.pt_settings(id,dealer_name,default_tasks) values (1,'New dealership',E'Mechanical inspection\nMOT check\nValet\nFinal inspection');
alter table public.pt_settings enable row level security;
revoke all on public.pt_settings from anon,authenticated;
grant select,update on public.pt_settings to authenticated;
create policy settings_read on public.pt_settings for select to authenticated using ((select pt_private.is_member()));
create policy settings_update on public.pt_settings for update to authenticated using ((select pt_private.is_admin())) with check ((select pt_private.is_admin()));
create table public.pt_vehicles (
 id uuid primary key default gen_random_uuid(), registration text not null unique check(registration=upper(registration) and registration !~ '\s' and length(registration) between 1 and 20),
 make text not null, model text not null, stage text not null default 'Newly arrived' check(stage in ('Newly arrived','Awaiting prep','In preparation','Ready for sale','Sold')),
 arrival_date date not null default current_date, ready_date date, sold_date date, mileage integer check(mileage>=0),
 purchase_price numeric(12,2) check(purchase_price>=0), sale_price numeric(12,2) check(sale_price>=0),
 location text, keys text, mot_due date, service_due date, recall text not null default 'Unknown' check(recall in ('Unknown','Clear','Outstanding')),
 image_url text check(image_url is null or image_url='' or image_url like 'https://%'), listing_url text check(listing_url is null or listing_url='' or listing_url like 'https://%'), notes text
);
create table public.pt_jobs (
 id uuid primary key default gen_random_uuid(), vehicle_id uuid not null references public.pt_vehicles,
 title text not null check(length(trim(title))>0), status text not null default 'Pending' check(status in ('Pending','In progress','Completed','Not required')),
 assigned_to uuid references public.pt_staff, due_date date, priority text not null default 'Normal' check(priority in ('Normal','High','Urgent')), notes text, completed_at timestamptz
);
create index on public.pt_jobs(vehicle_id,status);
create index on public.pt_jobs(assigned_to,due_date);
create table public.pt_suppliers(id uuid primary key default gen_random_uuid(),name text not null,type text,contact text,email text,phone text,notes text);
create table public.pt_costs(id uuid primary key default gen_random_uuid(),vehicle_id uuid not null references public.pt_vehicles,category text not null,description text not null,amount numeric(12,2) not null check(amount>=0),cost_date date not null,supplier_id uuid references public.pt_suppliers);
create index on public.pt_costs(vehicle_id,cost_date);
create table public.pt_appointments(id uuid primary key default gen_random_uuid(),vehicle_id uuid not null references public.pt_vehicles,title text not null,date date not null,time time,type text not null,assigned_to uuid references public.pt_staff,notes text);
create index on public.pt_appointments(date);
create table public.pt_parts(id uuid primary key default gen_random_uuid(),vehicle_id uuid not null references public.pt_vehicles,supplier_id uuid references public.pt_suppliers,name text not null,quantity integer not null check(quantity>0),amount numeric(12,2) check(amount>=0),expected_date date,status text not null check(status in ('Ordered','Received','Cancelled')),notes text);
create table public.pt_appraisals(id uuid primary key default gen_random_uuid(),vehicle_id uuid not null references public.pt_vehicles,date date not null,mileage integer check(mileage>=0),outcome text not null check(outcome in ('Needs review','Accepted','Rejected')),checks jsonb not null default '{}',damage text,appraiser text not null);
create table public.pt_photos(id uuid primary key default gen_random_uuid(),vehicle_id uuid not null references public.pt_vehicles,category text not null check(category in ('Damage','Appraisal','Sales')),caption text,path text not null unique);
create table public.pt_handover(id uuid primary key default gen_random_uuid(),vehicle_id uuid not null unique references public.pt_vehicles,collection_date date,checks jsonb not null default '{}',notes text,signed_off_at timestamptz,signed_off_by text);
create table public.pt_audit(id uuid primary key default gen_random_uuid(),created_at timestamptz not null default now(),actor_id uuid,actor_name text,entity text not null,action text not null,record_id text);
alter table public.pt_audit enable row level security;
revoke all on public.pt_audit from anon,authenticated;
grant select on public.pt_audit to authenticated;
create policy audit_admin_read on public.pt_audit for select to authenticated using ((select pt_private.is_admin()));

-- Active staff may read and modify operational records in this one dealer's database.
-- No data is shared with another dealer; no anonymous access or client-side deletes.
do $$ declare t text; begin
 foreach t in array array['vehicles','jobs','suppliers','costs','appointments','parts','appraisals','photos','handover'] loop
   execute format('alter table public.pt_%I enable row level security',t);
   execute format('revoke all on public.pt_%I from anon,authenticated',t);
   execute format('grant select,insert,update on public.pt_%I to authenticated',t);
   execute format('create policy member_read on public.pt_%I for select to authenticated using ((select pt_private.is_member()))',t);
   execute format('create policy member_insert on public.pt_%I for insert to authenticated with check ((select pt_private.is_member()))',t);
   execute format('create policy member_update on public.pt_%I for update to authenticated using ((select pt_private.is_member())) with check ((select pt_private.is_member()))',t);
 end loop;
end $$;

create function pt_private.open_jobs(v uuid) returns boolean language sql stable set search_path='' as $$
 select exists(select 1 from public.pt_jobs where vehicle_id=v and status not in ('Completed','Not required'))
$$;
create function pt_private.vehicle_guard() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='INSERT' and new.stage in ('Ready for sale','Sold') then raise exception 'New vehicles must enter preparation first'; end if;
 if new.stage in ('Ready for sale','Sold') and pt_private.open_jobs(new.id) then raise exception 'Outstanding jobs prevent readiness or sale'; end if;
 if new.stage='Sold' and not exists(select 1 from public.pt_handover where vehicle_id=new.id and signed_off_at is not null) then raise exception 'Handover sign-off required'; end if;
 return new;
end $$;
create trigger vehicle_guard before insert or update on public.pt_vehicles for each row execute function pt_private.vehicle_guard();
create function pt_private.new_vehicle_jobs() returns trigger language plpgsql set search_path='' as $$
begin
 insert into public.pt_jobs(vehicle_id,title)
 select new.id,trim(x) from regexp_split_to_table((select default_tasks from public.pt_settings where id=1),E'\n') x where trim(x)<>'';
 return new;
end $$;
create trigger vehicle_default_jobs after insert on public.pt_vehicles for each row execute function pt_private.new_vehicle_jobs();
create function pt_private.job_guard() returns trigger language plpgsql set search_path='' as $$
declare s text; begin
 select stage into s from public.pt_vehicles where id=new.vehicle_id for update;
 if s in ('Ready for sale','Sold') and new.status not in ('Completed','Not required') then raise exception 'Return vehicle to preparation before opening a job'; end if;
 if new.status='Completed' then new.completed_at=coalesce(new.completed_at,now()); else new.completed_at=null; end if;
 return new;
end $$;
create trigger job_guard before insert or update on public.pt_jobs for each row execute function pt_private.job_guard();
create function pt_private.handover_guard() returns trigger language plpgsql set search_path='' as $$
declare s text; c text; begin
 select stage into s from public.pt_vehicles where id=new.vehicle_id for update;
 if s='Sold' and new.signed_off_at is null then raise exception 'A sold vehicle requires signed handover'; end if;
 if new.signed_off_at is not null then
  if pt_private.open_jobs(new.vehicle_id) then raise exception 'Complete preparation jobs first'; end if;
  foreach c in array array['MOT / roadworthiness verified','Service requirements addressed','Mechanical inspection','Damage / bodywork resolved','Valet complete','Keys and manuals','V5C / paperwork checked','Final vehicle sign-off'] loop
    if coalesce(new.checks->c,'null'::jsonb)<>'true'::jsonb then raise exception 'All handover checks required'; end if;
  end loop;
  new.signed_off_at=now();
  new.signed_off_by=(select name from public.pt_staff where id=(select auth.uid()));
 end if;
 return new;
end $$;
create trigger handover_guard before insert or update on public.pt_handover for each row execute function pt_private.handover_guard();
create function pt_private.audit_event() returns trigger language plpgsql security definer set search_path='' as $$
begin
 insert into public.pt_audit(actor_id,actor_name,entity,action,record_id)
 values(auth.uid(),coalesce((select name from public.pt_staff where id=auth.uid()),'System'),tg_table_name,tg_op,case when tg_op='DELETE' then old.id::text else new.id::text end);
 return case when tg_op='DELETE' then old else new end;
end $$;
revoke all on function pt_private.audit_event() from public;
do $$ declare t text; begin
 foreach t in array array['staff','settings','vehicles','jobs','suppliers','costs','appointments','parts','appraisals','photos','handover'] loop
 execute format('create trigger audit_event after insert or update or delete on public.pt_%I for each row execute function pt_private.audit_event()',t);
 end loop;
end $$;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
 values('pt-vehicle-photos','pt-vehicle-photos',false,5242880,array['image/jpeg','image/png','image/webp']);
create policy pt_photo_read on storage.objects for select to authenticated using(bucket_id='pt-vehicle-photos' and (select pt_private.is_member()));
create policy pt_photo_insert on storage.objects for insert to authenticated with check(bucket_id='pt-vehicle-photos' and (select pt_private.is_member()));
commit;
-- After creating an invited/confirmed account in Supabase Auth, use SQL as project owner:
-- insert into public.pt_staff(id,name,role) values ('AUTH_USER_UUID','Dealer manager','admin');
