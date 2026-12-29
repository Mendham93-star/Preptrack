
-- Preserve existing and future manual service dates. Link only verified actual MOT test dates.
alter table public.vehicles add column if not exists last_service_date_source text;
alter table public.vehicles add column if not exists service_mot_auto boolean not null default true;
alter table public.vehicles add column if not exists service_mot_pending_expiry date;
update public.vehicles set last_service_date_source='manual',service_mot_auto=false where last_service_date is not null and last_service_date_source is null and not coalesce(sold,false) and coalesce(vehicle_status,'')<>'Sold' and archived_at is null and deleted_at is null;
create or replace function preptrack_internal.prep_link_mot_service_date()
returns trigger language plpgsql security definer set search_path='' as $$
declare t jsonb; test_date date; target date; uk_today date:=(now() at time zone 'Europe/London')::date; renewed boolean:=false;
begin
 if tg_op='INSERT' then
  if new.last_service_date is not null then new.last_service_date_source:='manual';new.service_mot_auto:=false; end if;
  new.service_mot_pending_expiry:=null;
  return new;
 end if;
 -- A manually entered or cleared service date always wins, even in the same write as a MOT renewal.
 if new.last_service_date is distinct from old.last_service_date then
  new.last_service_date_source:='manual';new.service_mot_auto:=false;new.service_mot_pending_expiry:=null;return new;
 end if;
 if coalesce(new.sold,false) or new.vehicle_status='Sold' or new.archived_at is not null or new.deleted_at is not null then return new;end if;
 if not new.service_mot_auto then new.service_mot_pending_expiry:=null;return new;end if;
 -- Explicitly resuming automatic linking preserves the existing service date until a later renewal.
 if not old.service_mot_auto and new.service_mot_auto then new.service_mot_pending_expiry:=null;return new;end if;
 renewed:=new.mot_expiry_date is not null and new.mot_expiry_date>=uk_today and new.mot_expiry_date is distinct from old.mot_expiry_date and (old.mot_expiry_date is null or new.mot_expiry_date>old.mot_expiry_date);
 if renewed then new.service_mot_pending_expiry:=new.mot_expiry_date;end if;
 if new.service_mot_pending_expiry is distinct from new.mot_expiry_date then new.service_mot_pending_expiry:=null;end if;
 target:=new.service_mot_pending_expiry;
 if target is null or target<uk_today or new.vehicle_api_check->>'source' is distinct from 'DVSA MOT History'
    or coalesce(new.vehicle_api_check->>'mot_status','')<>'PASSED'
    or upper(regexp_replace(coalesce(new.vehicle_api_check->>'registration',''),'[^A-Za-z0-9]','','g'))<>upper(regexp_replace(new.registration,'[^A-Za-z0-9]','','g'))
    or jsonb_typeof(new.vehicle_api_check->'mot_history') is distinct from 'array' then return new;end if;
 -- Use the actual passed test with this expiry; never subtract a year from the expiry.
 select item into t from jsonb_array_elements(new.vehicle_api_check->'mot_history') item
 where item->>'result'='PASSED' and item->>'expiry'=target::text and item->>'date' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
 order by item->>'date' desc limit 1;
 if t is null then return new;end if;
 begin test_date:=(t->>'date')::date;exception when others then return new;end;
 if test_date::text<>t->>'date' or test_date>uk_today or test_date>target then return new;end if;
 -- Never move an already-recorded service date backwards.
 if new.last_service_date is null or test_date>new.last_service_date then new.last_service_date:=test_date;new.last_service_date_source:='mot_same_day';end if;
 new.service_mot_pending_expiry:=null;
 return new;
end $$;
revoke all on function preptrack_internal.prep_link_mot_service_date() from public,anon,authenticated;
drop trigger if exists pt_link_mot_service_date on public.vehicles;
create trigger pt_link_mot_service_date before insert or update of mot_expiry_date,vehicle_api_check,last_service_date,service_mot_auto on public.vehicles for each row execute function preptrack_internal.prep_link_mot_service_date();
