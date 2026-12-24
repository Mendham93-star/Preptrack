-- OWNER BILLING ONLY: execute in a separate fresh Supabase project. Never dealer DB.
begin;
create schema if not exists pt_private;
revoke all on schema pt_private from public;
grant usage on schema pt_private to authenticated;
create table public.pt_staff(id uuid primary key references auth.users(id) on delete cascade,name text not null,role text not null default 'admin' check(role='admin'),active boolean not null default true);
create function pt_private.owner() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.pt_staff where id=(select auth.uid()) and active and role='admin')
$$;
revoke all on function pt_private.owner() from public;
grant execute on function pt_private.owner() to authenticated;
create table public.pt_billing_settings(id integer primary key check(id=1),business_name text not null,business_address text not null default '',email text not null default '',tax_number text,payment_details text not null default '',ready_to_issue boolean not null default false);
insert into public.pt_billing_settings(id,business_name) values (1,'PrepTrack');
create table public.pt_clients(id uuid primary key default gen_random_uuid(),name text not null,email text not null,address text not null default '',plan text not null,monthly_amount numeric(12,2) not null check(monthly_amount>=0),tax_rate numeric(5,2) not null default 0 check(tax_rate between 0 and 100),active boolean not null default true,start_month date not null check(extract(day from start_month)=1));
create sequence public.pt_invoice_seq;
create table public.pt_invoices(
 id uuid primary key default gen_random_uuid(),number text not null unique default ('PT-'||lpad(nextval('public.pt_invoice_seq')::text,7,'0')),
 client_id uuid not null references public.pt_clients,client_name text not null,client_address text not null,recipients text not null,
 period date not null check(extract(day from period)=1),issue_date date not null,due_date date not null,
 plan text not null,net_amount numeric(12,2) not null,tax_rate numeric(5,2) not null,total numeric(12,2) not null,
 issuer_name text not null,issuer_address text not null,issuer_email text not null,tax_number text,payment_details text not null,
 status text not null default 'Issued' check(status in ('Issued','Draft')),paid_at timestamptz,payment_reference text,
 created_at timestamptz not null default now(),unique(client_id,period)
);
create table public.pt_outbox(
 id uuid primary key default gen_random_uuid(),kind text not null check(kind in ('reminder','invoice')),
 client_id uuid not null references public.pt_clients,client_name text not null,invoice_id uuid references public.pt_invoices,
 period date not null,recipient text not null,scheduled_for date not null,subject text not null,message text not null,
 status text not null default 'Queued' check(status in ('Queued','Sending','Retry','Sent','Failed')),
 attempts integer not null default 0,provider_id text,last_error text,
 created_at timestamptz not null default now(),first_attempt_at timestamptz,next_attempt_at timestamptz not null default now(),lease_until timestamptz,sent_at timestamptz,
 unique(kind,client_id,period,recipient),check(kind<>'invoice' or invoice_id is not null)
);
create index on public.pt_outbox(status,next_attempt_at);
create table public.pt_invoice_events(id uuid primary key default gen_random_uuid(),invoice_id uuid references public.pt_invoices,event text not null,created_at timestamptz not null default now(),actor_id uuid,details text);
do $$ declare t text; begin
 foreach t in array array['staff','billing_settings','clients','invoices','outbox','invoice_events'] loop
 execute format('alter table public.pt_%I enable row level security',t);
 execute format('revoke all on public.pt_%I from anon,authenticated',t);
 execute format('grant select on public.pt_%I to authenticated',t);
 execute format('grant all on public.pt_%I to service_role',t);
 execute format('create policy owner_read on public.pt_%I for select to authenticated using ((select pt_private.owner()))',t);
 end loop;
end $$;
grant usage,select on sequence public.pt_invoice_seq to service_role;
grant insert,update on public.pt_clients to authenticated;
grant update on public.pt_billing_settings to authenticated;
grant update(paid_at,payment_reference) on public.pt_invoices to authenticated;
create policy owner_client_insert on public.pt_clients for insert to authenticated with check ((select pt_private.owner()));
create policy owner_client_update on public.pt_clients for update to authenticated using ((select pt_private.owner())) with check ((select pt_private.owner()));
create policy owner_settings_update on public.pt_billing_settings for update to authenticated using ((select pt_private.owner())) with check ((select pt_private.owner()));
create policy owner_payment_update on public.pt_invoices for update to authenticated using ((select pt_private.owner())) with check ((select pt_private.owner()));
create function pt_private.payment_event() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.id<>old.id then raise exception 'Invoice ID cannot change'; end if;
 if new.paid_at is distinct from old.paid_at or new.payment_reference is distinct from old.payment_reference then
  if new.paid_at is not null and (new.payment_reference is null or trim(new.payment_reference)='') then raise exception 'Payment reference required'; end if;
  insert into public.pt_invoice_events(invoice_id,event,actor_id,details) values(new.id,'Payment status changed',auth.uid(),coalesce(new.payment_reference,''));
 end if;
 return new;
end $$;
revoke all on function pt_private.payment_event() from public;
create trigger payment_event before update on public.pt_invoices for each row execute function pt_private.payment_event();

-- Only service_role can invoke this. Unique DB constraints prevent duplicate invoices/reminders.
-- The 20th starts the next-month reminder window; the 1st starts the invoice window.
-- Catch-up: a missed run is retried during that same calendar month.
create function public.pt_billing_cycle(p_day date default ((now() at time zone 'Europe/London')::date))
returns jsonb language plpgsql security invoker set search_path='' as $$
declare s public.pt_billing_settings%rowtype; c public.pt_clients%rowtype; i public.pt_invoices%rowtype;
 p date:=date_trunc('month',p_day)::date; nextp date:=(date_trunc('month',p_day)+interval '1 month')::date;
 rec text; inserted int:=0; reminders int:=0; queued int:=0; n int; msg text; invoice_new boolean;
begin
 perform pg_advisory_xact_lock(617245991);
 update public.pt_outbox set status='Failed',lease_until=null,last_error='Delivery uncertain; manual reconciliation required' where status in ('Sending','Retry') and (lease_until is null or lease_until<now()) and (attempts>=6 or first_attempt_at<now()-interval '23 hours');
 select * into s from public.pt_billing_settings where id=1;
 if not coalesce(s.ready_to_issue,false) or trim(s.business_name)='' or trim(s.business_address)='' or trim(s.email)='' or trim(s.payment_details)='' then
  return jsonb_build_object('enabled',false,'reason','Issuer details and enable flag required');
 end if;
 -- Current month invoice. Client start month is explicit and normally set to next month.
 for c in select * from public.pt_clients where active and start_month<=p loop
  select * into i from public.pt_invoices where client_id=c.id and period=p;
  invoice_new:=not found;
  if invoice_new then
   insert into public.pt_invoices(client_id,client_name,client_address,recipients,period,issue_date,due_date,plan,net_amount,tax_rate,total,issuer_name,issuer_address,issuer_email,tax_number,payment_details)
    values(c.id,c.name,c.address,c.email,p,p_day,p_day,c.plan,c.monthly_amount,c.tax_rate,round(c.monthly_amount*(1+c.tax_rate/100),2),s.business_name,s.business_address,s.email,s.tax_number,s.payment_details) returning * into i;
   inserted:=inserted+1;
   insert into public.pt_invoice_events(invoice_id,event) values(i.id,'Invoice issued');
  end if;
  for rec in select distinct lower(trim(x)) from regexp_split_to_table(i.recipients,'[,;]') x where trim(x)~'^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' loop
   msg:=format(E'Invoice %s\nFrom: %s\n%s\nBilling contact: %s\nBill to: %s\n%s\nInvoice date: %s\nDue date: %s\nPrepTrack %s subscription for %s\nNet: GBP %s\nTax (%s%%): GBP %s\nTotal: GBP %s\n%s\nPayment instructions: %s\n',i.number,i.issuer_name,i.issuer_address,i.issuer_email,i.client_name,i.client_address,i.issue_date,i.due_date,i.plan,to_char(i.period,'FMMonth YYYY'),i.net_amount,i.tax_rate,(i.total-i.net_amount),i.total,case when coalesce(i.tax_number,'')<>'' then 'Tax number: '||i.tax_number else '' end,i.payment_details);
   insert into public.pt_outbox(kind,client_id,client_name,invoice_id,period,recipient,scheduled_for,subject,message)
    values('invoice',c.id,i.client_name,i.id,p,rec,p,'PrepTrack invoice '||i.number,msg) on conflict do nothing;
   get diagnostics n=row_count;queued:=queued+n;
  end loop;
 end loop;
 -- Only start reminders on the 20th, with catch-up up to month end.
 if extract(day from p_day)>=20 then
  for c in select * from public.pt_clients where active and start_month<=nextp loop
   for rec in select distinct lower(trim(x)) from regexp_split_to_table(c.email,'[,;]') x where trim(x)~'^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' loop
    msg:=format(E'Hello %s,\nYour PrepTrack subscription invoice is scheduled to be issued on %s. The expected total is GBP %s. This is an advance reminder, not an invoice. Please contact %s with billing questions.\nThank you,\n%s',c.name,to_char(nextp,'DD FMMonth YYYY'),round(c.monthly_amount*(1+c.tax_rate/100),2),s.email,s.business_name);
    insert into public.pt_outbox(kind,client_id,client_name,period,recipient,scheduled_for,subject,message)
     values('reminder',c.id,c.name,nextp,rec,p+19,'PrepTrack: invoice due to be issued on 1 '||to_char(nextp,'FMMonth YYYY'),msg) on conflict do nothing;
    get diagnostics n=row_count;reminders:=reminders+n;
   end loop;
  end loop;
 end if;
 return jsonb_build_object('enabled',true,'invoices_created',inserted,'invoice_emails_queued',queued,'reminders_queued',reminders);
end $$;
revoke all on function public.pt_billing_cycle(date) from public,anon,authenticated;
grant execute on function public.pt_billing_cycle(date) to service_role;
-- Claim/lease a bounded batch; a stale attempt is retried with the same provider idempotency key.
create function public.pt_claim_billing_email(p_limit integer default 25) returns setof public.pt_outbox
language sql security invoker set search_path='' as $$
 with picked as (
  select id from public.pt_outbox where attempts<6 and ((status in ('Queued','Retry') and next_attempt_at<=now()) or (status='Sending' and lease_until<now()))
  and (select ready_to_issue from public.pt_billing_settings where id=1)
  order by next_attempt_at limit greatest(0,least(p_limit,50)) for update skip locked
 )
 update public.pt_outbox o set status='Sending',attempts=attempts+1,first_attempt_at=coalesce(first_attempt_at,now()),lease_until=now()+interval '10 minutes'
 from picked where o.id=picked.id returning o.*
$$;
revoke all on function public.pt_claim_billing_email(integer) from public,anon,authenticated;
grant execute on function public.pt_claim_billing_email(integer) to service_role;
commit;
-- Create the owner Auth user, then enroll the UUID:
-- insert into public.pt_staff(id,name,role) values ('OWNER_AUTH_UUID','PrepTrack owner','admin');
