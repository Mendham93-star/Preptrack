
-- Automatic journey completion; existing prep comments, staff assignments and history are preserved.
alter table public.prep_tasks add column if not exists auto_completion jsonb;
create or replace function preptrack_internal.advert_photo_source_key(url text)
returns text language plpgsql immutable strict set search_path='' as $$
declare payload text; spec jsonb; asset text; bucket text;
begin
 if url !~ '^https://images[.]netdirector[.]auto/[A-Za-z0-9_+/%=-]+$' or length(url)>8192 then return null; end if;
 payload:=substring(url from length('https://images.netdirector.auto/')+1);
 payload:=replace(replace(replace(replace(replace(replace(payload,'%3D','='),'%3d','='),'%2F','/'),'%2f','/'),'%2B','+'),'%2b','+');
 payload:=translate(payload,'-_','+/'); payload:=rtrim(payload,'='); payload:=payload||repeat('=',(4-length(payload)%4)%4);
 spec:=convert_from(decode(payload,'base64'),'UTF8')::jsonb;
 asset:=spec->>'key'; bucket:=spec->>'bucket';
 if bucket='nd-stock-ireland-production' and asset like 'ndstock/images/stock/%' and length(asset)<2048 then return bucket||':'||asset; end if;
 return null;
exception when others then return null;
end $$;
create or replace function preptrack_internal.prep_advert_photo_count(stock jsonb)
returns integer language sql immutable set search_path='' as $$
 select case when stock->>'physical_photo'='true' then
 (select count(distinct preptrack_internal.advert_photo_source_key(q.url))::integer from (
 select jsonb_array_elements_text(case when jsonb_typeof(stock->'photo_urls')='array' then stock->'photo_urls' else '[]'::jsonb end) url
 union all select stock->>'photo_url') q) else 0 end
$$;
create or replace function preptrack_internal.prep_auto_complete_vehicle()
returns trigger language plpgsql security definer set search_path='' as $$
declare mot_renewed boolean:=false; pictures_ready boolean:=false; n integer:=0;
begin
 if coalesce(new.sold,false) or new.vehicle_status='Sold' or new.archived_at is not null or new.deleted_at is not null then return null; end if;
 if tg_op='UPDATE' then
  if new.mot_expiry_date is distinct from old.mot_expiry_date and new.mot_expiry_date>= (now() at time zone 'Europe/London')::date
     and (old.mot_expiry_date is null or new.mot_expiry_date>old.mot_expiry_date)
     and not (coalesce(new.mot_date_source,'')='DVSA MOT History' and upper(coalesce(new.vehicle_api_check->>'mot_status','')) in ('FAIL','FAILED')) then mot_renewed:=true; end if;
  if new.advertised_stock is distinct from old.advertised_stock then
   n:=preptrack_internal.prep_advert_photo_count(new.advertised_stock);
   pictures_ready:=n>3 and preptrack_internal.prep_advert_photo_count(old.advertised_stock)<=3;
  end if;
 elsif tg_op='INSERT' then
  n:=preptrack_internal.prep_advert_photo_count(new.advertised_stock);pictures_ready:=n>3;
 end if;
 if mot_renewed then
  update public.prep_tasks set status='Completed',updated_at=now(),
   auto_completion=jsonb_build_object('rule','mot_renewed','mot_expiry_date',new.mot_expiry_date,'completed_at',now())
   where vehicle_id=new.id and lower(btrim(task)) in ('mot','service requirements','service') and status is distinct from 'Completed';
 end if;
 if pictures_ready then
  update public.prep_tasks set status='Completed',updated_at=now(),
   auto_completion=jsonb_build_object('rule','advert_photos','verified_links',n,'completed_at',now())
   where vehicle_id=new.id and lower(btrim(task)) in ('valeting','advertised with pictures','photos taken','photography') and status is distinct from 'Completed';
 end if;
 return null;
end $$;
create or replace function preptrack_internal.prep_auto_task_insert()
returns trigger language plpgsql security definer set search_path='' as $$
declare v public.vehicles%rowtype; n integer;
begin
 if tg_op='UPDATE' then
  -- A staff member can deliberately reopen or re-complete a stage; do not retain a stale automatic attribution.
  if new.status is distinct from old.status and new.auto_completion is not distinct from old.auto_completion then new.auto_completion:=null; end if;
  return new;
 end if;
 if new.status='Completed' or lower(btrim(new.task)) not in ('valeting','advertised with pictures','photos taken','photography') then return new; end if;
 select * into v from public.vehicles where id=new.vehicle_id;
 if not found or coalesce(v.sold,false) or v.vehicle_status='Sold' or v.archived_at is not null or v.deleted_at is not null then return new; end if;
 n:=preptrack_internal.prep_advert_photo_count(v.advertised_stock);
 if n>3 then new.status:='Completed';new.updated_at:=now();new.auto_completion:=jsonb_build_object('rule','advert_photos','verified_links',n,'completed_at',now());end if;
 return new;
end $$;
revoke all on function preptrack_internal.advert_photo_source_key(text) from public,anon,authenticated;
revoke all on function preptrack_internal.prep_advert_photo_count(jsonb) from public,anon,authenticated;
revoke all on function preptrack_internal.prep_auto_complete_vehicle() from public,anon,authenticated;
revoke all on function preptrack_internal.prep_auto_task_insert() from public,anon,authenticated;
drop trigger if exists pt_auto_vehicle_journey on public.vehicles;
create trigger pt_auto_vehicle_journey after insert or update of mot_expiry_date,advertised_stock on public.vehicles for each row execute function preptrack_internal.prep_auto_complete_vehicle();
drop trigger if exists pt_auto_task_journey on public.prep_tasks;
create trigger pt_auto_task_journey before insert or update of status on public.prep_tasks for each row execute function preptrack_internal.prep_auto_task_insert();
-- Backfill photo evidence for active vehicles only; not historic MOTs and no fabricated service dates.
with eligible as materialized (
 select id,preptrack_internal.prep_advert_photo_count(advertised_stock) as n from public.vehicles
 where not coalesce(sold,false) and coalesce(vehicle_status,'')<>'Sold' and archived_at is null and deleted_at is null
)
update public.prep_tasks t set status='Completed',updated_at=now(),auto_completion=jsonb_build_object('rule','advert_photos','verified_links',eligible.n,'completed_at',now())
from eligible where t.vehicle_id=eligible.id and eligible.n>3 and lower(btrim(t.task)) in ('valeting','advertised with pictures','photos taken','photography') and t.status is distinct from 'Completed';
