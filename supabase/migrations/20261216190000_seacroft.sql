-- Run SELECT prep_sync.step() in separate transactions until the report contains checked.
-- Only the existing hourly automation calls it. No local cron job.
create schema if not exists prep_sync;
revoke all on schema prep_sync from public,anon,authenticated;
create extension if not exists http schema extensions;
do $$declare f regprocedure;begin
for f in select p.oid::regprocedure from pg_proc p join pg_depend d on d.objid=p.oid and d.classid='pg_proc'::regclass and d.deptype='e' join pg_extension e on d.refobjid=e.oid where e.extname='http' loop
execute format('revoke execute on function %s from public, anon, authenticated',f);
end loop;end $$;
create table if not exists prep_sync.probe(content text);
create or replace view prep_sync.src as select v from prep_sync.probe,jsonb_array_elements(convert_from(decode(substring(content from 'data-js-context="([^"]+)"'),'base64'),'utf8')::jsonb->'vehicles') v;
create or replace function prep_sync.catalog() returns text language plpgsql set search_path='' as $$
declare h text; st int; cars jsonb; offers jsonb;
begin
select status,content into st,h from extensions.http_get('https://www.seacroftmablethorpe.co.uk/used-cars/');
if st is distinct from 200 then raise exception 'Seacroft HTTP %',st;end if;
cars:=convert_from(decode(substring(h from 'data-js-context="([^"]+)"'),'base64'),'utf8')::jsonb->'vehicles';
offers:=substring(h from '<script type="application/ld\+json">([^<]+)')::jsonb->'@graph'->1->'itemListElement';
if coalesce(jsonb_array_length(cars),0)=0 or jsonb_array_length(cars) is distinct from jsonb_array_length(offers) or exists(select 1 from jsonb_array_elements(cars) c where not exists(select from jsonb_array_elements(offers) o where o->>'url'='https://www.seacroftmablethorpe.co.uk'||(c->>'url'))) then raise exception 'Incomplete Seacroft catalogue';end if;
return h;end $$;
create or replace function public.prep_lookup_seacroft(plate text) returns jsonb language plpgsql security definer set search_path='' as $$
declare content text; reg text:=upper(regexp_replace(plate,'[[:space:]-]','','g')); car jsonb;
begin
if not public.is_admin() then raise exception 'Administrator only';end if;
if reg is null or reg !~ '^[A-Z0-9]{2,8}$' then raise exception 'Invalid registration';end if;
content:=prep_sync.catalog();
select (select jsonb_build_object('registration',c->>'registration','make',c->>'make','model',c->>'model','year',c->>'year','mileage',c->>'mileage','source','Seacroft') from jsonb_array_elements(convert_from(decode(substring(content from 'data-js-context="([^"]+)"'),'base64'),'utf8')::jsonb->'vehicles') c where upper(c->>'registration')=reg) into car;
return car;end $$;
revoke all on function public.prep_lookup_seacroft(text) from public,anon;
grant execute on function public.prep_lookup_seacroft(text) to authenticated;
create table if not exists prep_sync.pages(id text primary key,checked timestamptz,html text);
create or replace function prep_sync.fetch_page(v jsonb) returns text language plpgsql set search_path='' as $$
declare h text; st int; p text:=v->>'url'; begin
if p is null or p !~ '^/used-cars/[0-9]+-[A-Za-z0-9%._~-]+/$' then return 'bad path'; end if;
select status,content into st,h from extensions.http_get('https://www.seacroftmablethorpe.co.uk'||p);
if st<>200 then return 'HTTP '||st; end if;
if (convert_from(decode(substring(h from 'data-js-context="([^"]+)"'),'base64'),'utf8')::jsonb->'vehicle'->>'id') is distinct from (v->>'id') then return 'id mismatch'; end if;
insert into prep_sync.pages values(v->>'id',clock_timestamp(),h) on conflict(id) do update set checked=excluded.checked,html=excluded.html;return 'ok';
exception when others then return sqlerrm;end $$;
create or replace function prep_sync.original(d jsonb) returns text language sql immutable as $$select 'https://images.netdirector.auto/'||replace(encode(convert_to((d-'edits')::text,'utf8'),'base64'),E'\n','')$$;
create or replace function prep_sync.gallery(h text,reg text) returns jsonb language sql immutable as $$
with pics as (
select convert_from(decode(m[1],'base64'),'utf8')::jsonb d,i from regexp_matches(h,'class="big-image" data-src="https://images[.]netdirector[.]auto/([a-zA-Z0-9+/=_-]+)"','g') with ordinality x(m,i)
), unique_pics as (select d->>'key' k,min(i) i,min(prep_sync.original(d)) u from pics where d->>'bucket'='nd-stock-ireland-production' and d->>'key' like 'ndstock/images/stock/%' and strpos(upper(d->>'key'),'_'||reg||'_')>0 group by 1)
select coalesce(jsonb_agg(u order by i) filter(where k !~ '_(44cb944975320234cdd44b9700c397ef|a2c3b2a92af99d36ae3bd0a8fd09f37f)_'),'[]') from unique_pics $$;
create or replace view prep_sync.details as select v,checked,prep_sync.gallery(html,v->>'registration') pics,convert_from(decode(substring(html from 'data-js-context="([^"]+)"'),'base64'),'utf8')::jsonb->'vehicle' detail,
substring(html from '<script type="application/ld\+json">([^<]+)')::jsonb->'@graph'->1 offer,
array(select m[1] from regexp_matches(html,'<div class="item">([^<]+)</div>','g') m) features
from prep_sync.src join prep_sync.pages on v->>'id'=id;
create table if not exists prep_sync.history(finished timestamptz default now(),result jsonb);
create or replace function prep_sync.merge_stock() returns jsonb language plpgsql set search_path='' as $$
declare r record; oldrow public.vehicles%rowtype; a jsonb; reg text; sn text; chassis text; vid uuid; added int:=0; changed int:=0; total int:=0; photos int:=0; report jsonb; flags text[]:='{}'; sold_regs text[]:='{}'; count_src int; is_sale boolean;
begin
perform pg_advisory_xact_lock(7246201);
select count(*) into count_src from prep_sync.src;
if count_src<1 or count_src<>(select count(distinct v->>'registration') from prep_sync.src) or count_src<>(select count(distinct v->>'id') from prep_sync.src) or count_src<>(select count(distinct v->>'vin') from prep_sync.src) then raise exception 'Incomplete or duplicate stock';end if;
for r in select * from prep_sync.details loop
reg:=upper(regexp_replace(r.v->>'registration','[[:space:]]','','g'));sn:=r.v->>'id';chassis:=upper(r.v->>'vin');
if reg !~ '^[A-Z0-9]{2,8}$' or chassis !~ '^[A-HJ-NPR-Z0-9]{17}$' or r.checked<now()-interval '30 minutes' or r.detail->>'registration' is distinct from r.v->>'registration' or r.detail->>'vin' is distinct from r.v->>'vin' or r.detail->>'id' is distinct from sn or r.offer is null or nullif(r.v->>'make','') is null or nullif(r.v->>'model','') is null or r.v->>'price_now_raw' is distinct from r.detail->>'price_now_raw' then raise exception 'Stale or conflicting advert %',reg;end if;
total:=total+1;
select * into oldrow from public.vehicles where upper(regexp_replace(registration,'[[:space:]]','','g'))=reg for update;
if exists(select from public.vehicles where (upper(vin)=chassis or advertised_stock->>'listing_id'=sn or stock_number=sn) and id is distinct from oldrow.id) or oldrow.sold or oldrow.deleted_at is not null or oldrow.archived_at is not null or oldrow.vehicle_status='Sold' or upper(nullif(oldrow.vin,''))<>chassis or lower(oldrow.make)<>lower(r.v->>'make') or regexp_replace(lower(oldrow.model),'[^a-z0-9]','','g')<>regexp_replace(lower(r.v->>'model'),'[^a-z0-9]','','g') then flags:=array_append(flags,reg);continue;end if;
is_sale:=coalesce(r.offer->>'availability' in ('https://schema.org/SoldOut','http://schema.org/SoldOut','SoldOut') or r.detail->>'sold'='true',false);
if is_sale then
if oldrow.id is not null and oldrow.advertised_stock->>'listing_id'=sn and upper(oldrow.vin)=chassis then
update public.vehicles set sold=true,sold_at=now(),vehicle_status='Sold' where id=oldrow.id;
sold_regs:=array_append(sold_regs,reg);
else flags:=array_append(flags,reg);end if;continue;end if;
if r.v->>'images_count' is null or (r.v->>'images_count')::int is distinct from (r.detail->>'images_count')::int or jsonb_array_length(r.pics)<>(r.v->>'images_count')::int - (select count(distinct m[1]) from prep_sync.pages,regexp_matches(html,'class="big-image" data-src="https://images[.]netdirector[.]auto/([a-zA-Z0-9+/=_-]+)"','g') m where id=sn and convert_from(decode(m[1],'base64'),'utf8')::jsonb->>'key' ~ '_(44cb944975320234cdd44b9700c397ef|a2c3b2a92af99d36ae3bd0a8fd09f37f)_') then raise exception 'Gallery mismatch %',reg;end if;
a:=(coalesce(oldrow.advertised_stock,'{}')-'photo_url'-'photo_urls')||jsonb_strip_nulls(jsonb_build_object(
'source','Seacroft website','listing_id',sn,'listing_url','https://www.seacroftmablethorpe.co.uk'||(r.v->>'url'),
'year',(r.v->>'year')::int,'variant',r.v->>'variant','fuel',r.v->>'fuel','transmission',r.v->>'transmission','colour',coalesce(nullif(r.detail->>'exterior_colour',''),regexp_replace(substring(r.offer->'itemOffered'->>'vehicleConfiguration' from 'finished in ([A-Za-z -]{3,35}?) and '),'^a striking | paint$','','gi')),
'price_gbp',(r.v->>'price_now_raw')::numeric,'mileage',replace(split_part(r.v->>'mileage',' ',1),',','')::int,
'specifications',r.offer->'itemOffered','features',r.features,'details',r.detail-array['finance','snowplow_vehicle_context','snowplow_dealer_context','page_views','image','css_class','latitude','longitude','converted_latitude','converted_longitude','vin'],
'photo_urls',r.pics,'photo_count',jsonb_array_length(r.pics),'photo_url',r.pics->>0,'physical_photo',jsonb_array_length(r.pics)>0));
photos:=photos+jsonb_array_length(r.pics);
if oldrow.id is null then
insert into public.vehicles(registration,make,model,vin,stock_number,advertised_stock,vehicle_status) values(reg,r.v->>'make',r.v->>'model',chassis,sn,a,'Newly arrived') returning id into vid;
insert into public.prep_tasks(vehicle_id,task,status) select vid,t,'Pending' from unnest(array['On Site','Pre Sales Check','Service Requirements','Damage Check','Valeting','Advertised with Pictures','MOT']) t;
added:=added+1;
elsif oldrow.advertised_stock is distinct from a or nullif(oldrow.vin,'') is null then
update public.vehicles set advertised_stock=a,vin=coalesce(nullif(vin,''),chassis) where id=oldrow.id;
changed:=changed+1;end if;
end loop;
if total<>count_src then raise exception 'Missing pages';end if;
report:=jsonb_build_object('checked',total,'added',added,'updated',changed,'photos',photos,'sold',sold_regs,'review',flags,'missing',array(select registration from public.vehicles b where not sold and deleted_at is null and archived_at is null and advertised_stock ? 'listing_id' and not exists(select from prep_sync.src where v->>'id'=b.advertised_stock->>'listing_id')));
insert into prep_sync.history(result) values(report);return report;end $$;
create table if not exists prep_sync.batch(started timestamptz,finished boolean);
create or replace function prep_sync.step() returns jsonb language plpgsql set search_path='' as $$
declare t timestamptz; h text; car jsonb; msg text; pending int; rep jsonb; rec record; item jsonb; offer jsonb; gone text[]:='{}';
begin
perform pg_advisory_xact_lock(7246201);
select started into t from prep_sync.batch where not finished and started>now()-interval '20 minutes';
if t is null then
h:=prep_sync.catalog();
delete from prep_sync.probe;
insert into prep_sync.probe values(h);
delete from prep_sync.batch;
t:=clock_timestamp();
insert into prep_sync.batch values(t,false);
end if;
for car in select v from prep_sync.src where not exists(select from prep_sync.pages where id=v->>'id' and checked>=t) order by v->>'id' limit 5 loop
msg:=prep_sync.fetch_page(car);
if msg is distinct from 'ok' then return jsonb_build_object('error',msg,'listing',car->>'id');end if;
end loop;
select count(*) into pending from prep_sync.src where not exists(select from prep_sync.pages where id=v->>'id' and checked>=t);
if pending>0 then return jsonb_build_object('remaining',pending);end if;
rep:=prep_sync.merge_stock();
for rec in select id,registration,vin,advertised_stock->>'listing_id' sn,advertised_stock->>'listing_url' url from public.vehicles where registration in (select jsonb_array_elements_text(rep->'missing')) order by registration limit 5 loop
if rec.url ~ '^https://www[.]seacroftmablethorpe[.]co[.]uk/used-cars/[0-9]+-[A-Za-z0-9%._~-]+/$' then
select content into h from extensions.http_get(rec.url) where status=200;
item:=convert_from(decode(substring(h from 'data-js-context="([^"]+)"'),'base64'),'utf8')::jsonb->'vehicle';
offer:=substring(h from '<script type="application/ld\+json">([^<]+)')::jsonb->'@graph'->1;
if item->>'id'=rec.sn and item->>'vin'=rec.vin and item->>'registration'=rec.registration and (item->>'sold'='true' or offer->>'availability' in ('https://schema.org/SoldOut','http://schema.org/SoldOut','SoldOut')) then
update public.vehicles set sold=true,sold_at=now(),vehicle_status='Sold' where id=rec.id and not sold and deleted_at is null and archived_at is null and vin=rec.vin and registration=rec.registration;
if found then gone:=array_append(gone,rec.registration);end if;
end if;
end if;
end loop;
rep:=rep||jsonb_build_object('sold',(rep->'sold')||to_jsonb(gone),'missing',(rep->'missing')-gone);
update prep_sync.history set result=rep where finished=now();
update prep_sync.batch set finished=true;
delete from prep_sync.pages where checked<t;
return rep;end $$;
create or replace view prep_sync.verification as
select count(*) listings,count(distinct b.id) matched,count(distinct b.vin) vins,
count(*) filter(where b.deleted_at is null and b.archived_at is null and not b.sold) active_matches,
coalesce(sum(jsonb_array_length(b.advertised_stock->'photo_urls')),0) photo_links,
count(*) filter(where (b.advertised_stock->>'price_gbp')::numeric is distinct from (s.v->>'price_now_raw')::numeric or b.vin is distinct from s.v->>'vin' or b.advertised_stock->>'listing_id' is distinct from s.v->>'id') discrepancies
from prep_sync.src s left join public.vehicles b on upper(regexp_replace(b.registration,'[[:space:]]','','g'))=s.v->>'registration';